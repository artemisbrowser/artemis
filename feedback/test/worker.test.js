// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import assert from "node:assert/strict";
import { beforeEach, describe, test } from "node:test";
import worker from "../src/index.js";

const REPO = "artemisbrowser/artemis-feedback";
const PUBLIC = "artemisbrowser/artemis";
const PNG = Buffer.from([
  0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13,
]).toString("base64");
const JPEG = Buffer.from([
  0xff, 0xd8, 0xff, 0xe0, 0, 16, 0x4a, 0x46, 0x49,
]).toString("base64");

let env, gh;

// GitHub's issues, comments and contents endpoints, in memory.
function fakeGitHub() {
  const state = {
    issues: [],
    // issues filed on the public repo
    shared: [],
    comments: [],
    files: new Map(),
    calls: [],
    down: false,
    // (method, path) => true fails that call with a 503
    refuse: () => false,
  };
  globalThis.fetch = async (url, init = {}) => {
    const { pathname: full, searchParams } = new URL(url);
    const method = init.method ?? "GET";
    const body = init.body && JSON.parse(init.body);
    if (full.startsWith(`/repos/${PUBLIC}/`)) {
      const path = full.slice(`/repos/${PUBLIC}`.length);
      state.calls.push({ method, path, body, headers: init.headers, public: true });
      if (state.down || state.refuse(method, path, true))
        return Response.json({ message: "down" }, { status: 503 });
      if (method !== "POST" || path !== "/issues")
        return Response.json({ message: "unexpected" }, { status: 418 });
      const n = state.shared.length + 1;
      const issue = { ...body, number: n, html_url: `https://github.com/${PUBLIC}/issues/${n}` };
      state.shared.push(issue);
      return Response.json(issue, { status: 201 });
    }
    const path = full.replace(`/repos/${REPO}`, "");
    state.calls.push({ method, path, body, headers: init.headers });
    if (state.down || state.refuse(method, path))
      return Response.json({ message: "down" }, { status: 503 });
    let m;
    if (method === "POST" && path === "/issues") {
      const issue = {
        ...body,
        number: state.issues.length + 1,
        state: "open",
        state_reason: null,
      };
      state.issues.push(issue);
      return Response.json(issue, { status: 201 });
    }
    if ((m = path.match(/^\/issues\/(\d+)$/))) {
      const issue = state.issues[m[1] - 1];
      if (!issue)
        return Response.json({ message: "Not Found" }, { status: 404 });
      if (method === "PATCH")
        Object.assign(issue, body, { state_reason: "reopened" });
      return Response.json(issue);
    }
    if ((m = path.match(/^\/issues\/(\d+)\/comments$/))) {
      if (method === "GET") {
        const since = searchParams.get("since") ?? "";
        return Response.json(
          state.comments.filter(
            (c) => c.issue === Number(m[1]) && c.updated_at >= since,
          ),
        );
      }
      const at = new Date().toISOString();
      state.comments.push({ issue: Number(m[1]), ...body, updated_at: at });
      return Response.json({ id: state.comments.length }, { status: 201 });
    }
    if ((m = path.match(/^\/contents\/(.+)$/))) {
      const file = { html_url: `https://github.com/${REPO}/blob/main/${m[1]}` };
      if (method === "GET")
        return state.files.has(m[1])
          ? Response.json(file)
          : Response.json({ message: "Not Found" }, { status: 404 });
      if (state.files.has(m[1]))
        return Response.json(
          { message: '"sha" wasn\'t supplied.' },
          { status: 422 },
        );
      state.files.set(m[1], body);
      return Response.json({ content: file }, { status: 201 });
    }
    return Response.json({ message: "unexpected" }, { status: 418 });
  };
  return state;
}

const limiter = (limit) => {
  const hits = new Map();
  return {
    async limit({ key }) {
      hits.set(key, (hits.get(key) ?? 0) + 1);
      return { success: hits.get(key) <= limit };
    },
  };
};

function makeEnv() {
  const kv = new Map();
  const env = {
    PUBLIC_REPO: PUBLIC,
    PRIVATE_REPO: REPO,
    GITHUB_TOKEN: "test-token",
    PUBLIC_TOKEN: "public-token",
    kv,
    writes: 0,
    // set to make every put throw, as KV does past its write limits
    kvFull: false,
    SIGS: {
      async get(key, type) {
        const v = kv.get(key) ?? null;
        return v !== null && type === "json" ? JSON.parse(v) : v;
      },
      async put(key, value) {
        if (env.kvFull) throw new Error("KV put() limit exceeded for the day.");
        env.writes++;
        kv.set(key, value);
      },
    },
    ADDRESS_LIMITER: limiter(6),
    PUBLIC_LIMITER: limiter(2),
  };
  return env;
}

beforeEach(() => {
  gh = fakeGitHub();
  env = makeEnv();
});

const base = (kind, build = "100") => ({
  kind,
  install: "3F2504E0-4F89-41D3-9A0C-0305E82C3301",
  app: { version: "1.0", build },
  os: "macOS 27.2 (26C5)",
  model: "Mac14,2",
  arch: "arm64",
});
const feedback = (extra = {}) => ({
  ...base("feedback"),
  feedback: {
    category: "bug",
    message: "The sidebar flickers.\nSecond line.",
    ...extra,
  },
});
const ev = (
  sig,
  message = "WebContent process crashed",
  t = "2026-10-29T12:00:00Z",
) => ({
  t,
  level: "error",
  area: "webcontent",
  message,
  sig,
});
const errors = (build, ...events) => ({ ...base("errors", build), events });
const crashReport = (build, sig = "c0ffee") => ({
  ...base("crash", build),
  crashes: [
    {
      sig,
      summary: "EXC_BAD_ACCESS in TabManager.select",
      payload: { callStackTree: { frames: ["a", "b"] } },
    },
  ],
});

// the released list, oldest first, as feedback/released.sh writes it
const RELEASED = ["0698e2b3", "4b732a64", "93791f98", "a5f01c22"];
const released = (r, commit) => ({ ...r, app: { ...r.app, commit } });
// closed after the fix shipped, its closer naming the first released build with it
function closeWithFix(n, sha, at = "2026-12-10T20:00:00Z") {
  env.kv.set("released", RELEASED.join("\n"));
  Object.assign(gh.issues[n - 1], { state: "closed", state_reason: "completed", closed_at: at });
  gh.comments.push({ issue: n, body: `Fixed in ${sha}\n\nShipped in the nightly.`, updated_at: at });
}

function post(body, headers = {}) {
  return worker.fetch(
    new Request("https://feedback.test/v1/reports", {
      method: "POST",
      headers: {
        "content-type": "application/json",
        "cf-connecting-ip": "203.0.113.7",
        ...headers,
      },
      body: typeof body === "string" ? body : JSON.stringify(body),
    }),
    env,
  );
}

async function rejects(body, field) {
  const res = await post(body);
  assert.equal(res.status, 400, JSON.stringify(body).slice(0, 200));
  if (field) assert.equal((await res.json()).error, `invalid ${field}`);
}

describe("routing", () => {
  test("GET / is a one-line ok, other paths 404, other methods 405", async () => {
    assert.equal(
      await (
        await worker.fetch(new Request("https://feedback.test/"), env)
      ).text(),
      "ok\n",
    );
    assert.equal(
      (await worker.fetch(new Request("https://feedback.test/v1/other"), env))
        .status,
      404,
    );
    const res = await worker.fetch(
      new Request("https://feedback.test/v1/reports"),
      env,
    );
    assert.equal(res.status, 405);
    assert.equal(res.headers.get("allow"), "POST");
  });
});

describe("validation", () => {
  test("accepts a minimal feedback report", async () => {
    const res = await post(feedback());
    assert.equal(res.status, 201);
    assert.match((await res.json()).id, /^[0-9a-f]{32}$/);
  });

  test("rejects malformed shapes", async () => {
    await rejects("{not json");
    await rejects("[]", "kind");
    await rejects({ ...feedback(), kind: "spam" }, "kind");
    await rejects({ ...feedback(), extra: 1 }, "extra");
    await rejects({ ...feedback(), crashes: [] }, "crashes");
    await rejects({ ...feedback(), install: "not-a-uuid" }, "install");
    await rejects({ ...feedback(), app: { version: "1.0" } }, "app.build");
    await rejects({ ...feedback(), os: "" }, "os");
    await rejects({ ...feedback(), model: "x".repeat(65) }, "model");
    await rejects({ ...base("feedback") }, "feedback");
    await rejects(feedback({ category: "rant" }), "feedback.category");
    await rejects(feedback({ message: "   " }), "feedback.message");
    await rejects(feedback({ message: "x".repeat(8001) }), "feedback.message");
    await rejects(feedback({ email: "nope" }), "feedback.email");
    await rejects(feedback({ page: "" }), "feedback.page");
    await rejects({ ...feedback(), diagnostics: [] }, "diagnostics");
    await rejects(
      { ...feedback(), diagnostics: { blob: "x".repeat(33 * 1024) } },
      "diagnostics",
    );
    await rejects({ ...errors("1"), events: [] }, "events");
    await rejects(
      errors("1", { ...ev("ab"), level: "info" }),
      "events[0].level",
    );
    await rejects(errors("1", { ...ev("ab"), t: "yesterday" }), "events[0].t");
    await rejects(errors("1", ev("not hex")), "events[0].sig");
    await rejects(
      errors("1", ...Array.from({ length: 101 }, () => ev("ab"))),
      "events",
    );
    await rejects(
      { ...base("errors"), events: [ev("ab")], feedback: feedback().feedback },
      "feedback",
    );
    await rejects(
      {
        ...crashReport("1"),
        crashes: [{ sig: "ab", summary: "x", payload: "text" }],
      },
      "crashes[0].payload",
    );
    const nested = "[".repeat(200000) + "]".repeat(200000);
    await rejects(
      JSON.stringify({
        ...crashReport("1"),
        diagnostics: { a: "DEEP" },
      }).replace('"DEEP"', nested),
    );
    await rejects(
      JSON.stringify(crashReport("1")).replace(
        '{"callStackTree"',
        `{"x":${nested},"callStackTree"`,
      ),
    );
  });

  test("rejects attachments by type, content, size, count and name", async () => {
    const shot = (a) => ({
      ...feedback(),
      attachments: [
        { name: "screenshot.png", type: "image/png", data: PNG, ...a },
      ],
    });
    await rejects(shot({ type: "image/gif" }), "attachments[0].type");
    await rejects(shot({ type: "image/jpeg" }), "attachments[0].data");
    await rejects(shot({ data: "!!!!" }), "attachments[0].data");
    await rejects(shot({ data: PNG.slice(0, -1) }), "attachments[0].data");
    await rejects(shot({ name: "../etc/passwd" }), "attachments[0].name");
    const big = Buffer.alloc(2 * 1024 * 1024 + 3);
    Buffer.from(PNG, "base64").copy(big);
    await rejects(
      shot({ data: big.toString("base64") }),
      "attachments[0].data",
    );
    const one = { name: "a.png", type: "image/png", data: PNG };
    await rejects(
      { ...feedback(), attachments: [one, { ...one, name: "b.png" }] },
      "attachments",
    );
    assert.equal(gh.calls.length, 0);
  });

  test("413 on a declared or actual body over 4 MB, 400 on the wrong content type", async () => {
    assert.equal(
      (
        await post(feedback(), {
          "content-length": String(4 * 1024 * 1024 + 1),
        })
      ).status,
      413,
    );
    const huge = JSON.stringify(
      feedback({ message: "x".repeat(4 * 1024 * 1024) }),
    );
    assert.equal((await post(huge)).status, 413);
    assert.equal(
      (await post(feedback(), { "content-type": "text/plain" })).status,
      400,
    );
    assert.equal(gh.calls.length, 0);
  });

  test("429 past six reports a minute from one address, whatever the install", async () => {
    const from = (i) => ({
      ...feedback(),
      install: `3F2504E0-4F89-41D3-9A0C-${String(i).padStart(12, "0")}`,
    });
    for (let i = 0; i < 6; i++)
      assert.equal((await post(from(i))).status, 201);
    const res = await post(from(6));
    assert.equal(res.status, 429);
    assert.equal(res.headers.get("retry-after"), "60");
    assert.equal(
      (await post(from(7), { "cf-connecting-ip": "198.51.100.1" })).status,
      201,
    );
  });

  test("an IPv6 /64 counts as one address", async () => {
    const hosts = [
      "2001:db8:1:2::a",
      "2001:0DB8:0001:0002:ffff::1",
      "2001:db8:1:2:3:4:5:6",
      "2001:db8:1:2::",
      "2001:db8:1:2:aaaa::bbbb",
      "2001:db8:1:2:0:0:0:7",
    ];
    for (const [i, ip] of hosts.entries())
      assert.equal(
        (await post(feedback({ message: `m${i}` }), { "cf-connecting-ip": ip }))
          .status,
        201,
        ip,
      );
    const again = { "cf-connecting-ip": "2001:db8:1:2:9::9" };
    assert.equal((await post(feedback(), again)).status, 429);
    const next = { "cf-connecting-ip": "2001:db8:1:3::1" };
    assert.equal((await post(feedback(), next)).status, 201);
  });

  test("past two public issues a minute from one address, feedback is filed privately", async () => {
    for (let i = 0; i < 3; i++) {
      const res = await post(feedback({ message: `report ${i}` }));
      assert.equal(res.status, 201);
      assert.equal((await res.json()).issue === undefined, i === 2);
    }
    assert.equal(gh.shared.length, 2);
    assert.equal(gh.issues.length, 3);
    assert.deepEqual(gh.issues[2].labels, ["feedback", "bug"]);
    assert.match(gh.issues[2].body, /Public issue \| ` held back by the rate limit `/);
  });

  test("502 when GitHub fails", async () => {
    gh.down = true;
    assert.equal((await post(feedback())).status, 502);
    assert.equal((await post(errors("1", ev("ab")))).status, 502);
  });
});

describe("feedback issues", () => {
  test("title, labels, metadata table and authenticated call", async () => {
    await post(
      feedback({
        email: "tester@example.com",
        page: "https://example.com/a|b",
      }),
    );
    const [issue] = gh.issues;
    assert.equal(issue.title, "[bug] The sidebar flickers.");
    assert.deepEqual(issue.labels, ["feedback", "bug", "public"]);
    assert.match(issue.body, /\| App \| ` 1\.0 \(100\) ` \|/);
    assert.match(issue.body, /\| Install \| ` 3f2504e0 ` \|/);
    assert.match(issue.body, /\| Email \| ` tester@example\.com ` \|/);
    assert.match(
      issue.body,
      /\| Page \| ` https:\/\/example\.com\/a\\\|b ` \|/,
    );
    const call = gh.calls.find((c) => !c.public);
    assert.equal(call.headers.authorization, "Bearer test-token");
    assert.equal(call.headers["user-agent"], "artemis-feedback");
  });

  test("the public issue carries the words only, and the reply links it", async () => {
    const res = await post(
      feedback({ email: "tester@example.com", page: "https://bank.example/acct" }),
    );
    const [shared] = gh.shared;
    assert.equal(shared.title, "[bug] The sidebar flickers.");
    assert.deepEqual(shared.labels, ["from-app", "bug"]);
    assert.match(shared.body, /\| App \| ` 1\.0 \(100\) ` \|/);
    for (const secret of ["tester@example.com", "bank.example", "3f2504e0", "Mac14,2"])
      assert.ok(!shared.body.includes(secret), `public issue leaks ${secret}`);
    assert.equal((await res.json()).issue, shared.html_url);
    assert.equal(gh.calls.find((c) => c.public).headers.authorization, "Bearer public-token");
    assert.match(gh.issues[0].body, /Public issue \| ` https:\/\/github\.com\/artemisbrowser\/artemis\/issues\/1 `/);
  });

  test("a beta or nightly build labels its issues and shows its channel and commit", async () => {
    const app = {
      version: "1.0.0 Nightly Nov 9",
      build: "1000002.26110904",
      channel: "nightly",
      commit: "157d2c95",
    };
    await post({ ...feedback(), app });
    assert.deepEqual(gh.shared[0].labels, ["from-app", "bug", "nightly"]);
    assert.deepEqual(gh.issues[0].labels, [
      "feedback",
      "bug",
      "nightly",
      "public",
    ]);
    assert.match(
      gh.issues[0].body,
      /\| Channel \| ` nightly ` \|\n\| Commit \| ` 157d2c95 ` \|/,
    );
    await post(errors("100", ev("ab")));
    await post({
      ...errors("1000002.26110904", ev("ab")),
      app: { ...app, channel: "beta" },
    });
    assert.deepEqual(gh.issues[1].labels, ["error"]);
    assert.match(
      gh.comments[0].body,
      /^Build ` 1000002\.26110904 ` \(beta\) hits this\.\n/,
    );
    await post({ ...feedback(), app: { ...app, channel: "release" } });
    assert.deepEqual(gh.issues.at(-1).labels, ["feedback", "bug", "public"]);
  });

  test("a malformed app.channel or app.commit is dropped, the report kept", async () => {
    const app = { version: "1.0", build: "1", channel: "alpha", commit: "157d2c95-dirty" };
    assert.equal((await post({ ...feedback(), app })).status, 201);
    assert.deepEqual(gh.issues[0].labels, ["feedback", "bug", "public"]);
    assert.doesNotMatch(gh.issues[0].body, /Channel|Commit|alpha|dirty/);
    assert.equal((await post({ ...feedback(), app: { ...app, commit: 12345678 } })).status, 201);
    assert.doesNotMatch(gh.issues.at(-1).body, /Commit/);
  });

  test("a private report files nothing public", async () => {
    const res = await post(feedback({ private: true }));
    assert.equal(gh.shared.length, 0);
    assert.equal(gh.issues.length, 1);
    assert.deepEqual(gh.issues[0].labels, ["feedback", "bug"]);
    assert.equal((await res.json()).issue, undefined);
  });

  test("a retried report links the same public issue without filing again", async () => {
    const report = feedback();
    const first = await (await post(report)).json();
    const again = await (await post(report)).json();
    assert.equal(gh.shared.length, 1);
    assert.equal(again.issue, first.issue);
  });

  test("long first lines are cut to 80 characters", async () => {
    await post(feedback({ message: "y".repeat(200) }));
    assert.equal(gh.issues[0].title, `[bug] ${"y".repeat(79)}…`);
  });

  test("mentions, HTML, images and links in the message are neutralised", async () => {
    const message = [
      "Hey @fin and @artemis/team, (@admin)",
      '<img src="https://evil.test/x.png"> <script>alert(1)</script>',
      "![pixel](https://evil.test/p.png) [click me](https://evil.test)",
      "&#64;fin **bold** `code` | table |",
      "```",
      "</details>",
    ].join("\n");
    await post({
      ...feedback({ message }),
      diagnostics: { note: "```\n@fin" },
    });
    const { body, title } = gh.issues[0];
    assert.doesNotMatch(body, /(^|\W)@\w/, "no live mention");
    assert.doesNotMatch(title, /(^|\W)@\w/, "no live mention in the title");
    assert.match(body, /@\u200bfin and @\u200bartemis\/team, \(@\u200badmin\)/);
    assert.doesNotMatch(body, /(^|[^\\])<(img|script)/);
    assert.doesNotMatch(body, /(^|[^\\])!\[/);
    assert.doesNotMatch(body, /(^|[^\\])\[click/);
    assert.match(body, /\\!\\\[pixel\\\]\(https:\/\/evil\.test\/p\.png\)/);
    assert.match(
      body,
      /\\&\\#64;fin \\\*\\\*bold\\\*\\\* \\`code\\` \\\| table \\\|/,
    );
    assert.ok(
      body
        .split("\n")
        .slice(0, 6)
        .every((line) => line.startsWith("> ")),
      "every message line is quoted",
    );
    assert.equal(
      body.match(/<\/details>/g).length,
      1,
      "user text cannot close the details block",
    );
    assert.match(
      body,
      /````json\n[^]*```\\n@fin[^]*\n````/,
      "fence outgrows backtick runs in the content",
    );
  });

  test("math, setext headings, rules and lists in the message stay literal", async () => {
    const message = [
      "$$\\huge x$$ and $`y`$",
      "Heading",
      "---",
      "Other",
      "===",
      "- item",
      "+ item",
      "  12. item",
      "3) item",
    ].join("\n");
    await post(feedback({ message }));
    const quoted = gh.issues[0].body.split("\n\n")[0];
    assert.equal(
      quoted,
      [
        "> $\u200b$\u200b\\\\huge x$\u200b$\u200b and $\u200b\\`y\\`$\u200b",
        "> Heading",
        "> \\-\\-\\-",
        "> Other",
        "> \\=\\=\\=",
        "> \\- item",
        "> \\+ item",
        ">   12\\. item",
        "> 3\\) item",
      ].join("\n"),
    );
  });

  test("an email address is not a mention and stays intact", async () => {
    await post(feedback({ message: "Reach me at tester@example.com" }));
    assert.match(gh.issues[0].body, /> Reach me at tester@example\.com/);
  });

  test("an attachment is committed by month and embedded as a raw blob image", async () => {
    const report = {
      ...feedback(),
      attachments: [{ name: "screenshot.jpg", type: "image/jpeg", data: JPEG }],
    };
    const { id } = await (await post(report)).json();
    const month = new Date().toISOString().slice(0, 7).replace("-", "/");
    const shot = `attachments/${month}/${id}-screenshot.jpg`;
    assert.deepEqual([...gh.files.keys()], [shot]);
    assert.equal(gh.files.get(shot).content, JPEG);
    assert.deepEqual(
      gh.calls.filter((c) => !c.public).map((c) => c.method),
      ["PUT", "POST"],
      "files land before the issue that embeds them",
    );
    assert.ok(
      gh.issues[0].body.includes(
        `![screenshot.jpg](https://github.com/${REPO}/blob/main/${shot}?raw=true)`,
      ),
    );
  });

  test("a retry reuses its committed attachments and never files twice", async () => {
    const report = {
      ...feedback(),
      attachments: [{ name: "screenshot.jpg", type: "image/jpeg", data: JPEG }],
    };
    gh.refuse = (method, path) => method === "POST" && path === "/issues";
    assert.equal((await post(report)).status, 502);
    gh.refuse = () => false;
    const first = await (await post(report)).json();
    assert.equal(gh.files.size, 1);
    assert.equal(gh.issues.length, 1);
    assert.ok(
      gh.issues[0].body.includes(`${first.id}-screenshot.jpg?raw=true`),
    );

    const again = await post(report);
    assert.equal(again.status, 201);
    assert.equal((await again.json()).id, first.id);
    assert.equal(gh.issues.length, 1);
    assert.equal(gh.files.size, 1);
  });

  test("a retry after the private issue failed files no second public issue", async () => {
    const report = feedback();
    gh.refuse = (method, path, isPublic) =>
      !isPublic && method === "POST" && path === "/issues";
    assert.equal((await post(report)).status, 502);
    gh.refuse = () => false;
    const res = await post(report);
    assert.equal(res.status, 201);
    assert.equal(gh.shared.length, 1);
    assert.equal((await res.json()).issue, gh.shared[0].html_url);
    assert.ok(gh.issues[0].body.includes(gh.shared[0].html_url));
  });

  test("events and diagnostics sit in collapsed details", async () => {
    await post({
      ...feedback(),
      events: [ev("ab", "boom")],
      diagnostics: { tabs: 3 },
    });
    const { body } = gh.issues[0];
    assert.match(
      body,
      /<details><summary>Events \(1\)<\/summary>\n\n```\n2026-10-29T12:00:00Z error webcontent: boom\n```\n\n<\/details>/,
    );
    assert.match(
      body,
      /<details><summary>Diagnostics<\/summary>\n\n```json\n\{\n  "tabs": 3\n\}\n```/,
    );
  });
});

describe("signature grouping", () => {
  test("one issue per signature; repeats on the same build write nothing", async () => {
    assert.equal(
      (await post(errors("100", ev("AB"), ev("ab"), ev("cd", "other")))).status,
      201,
    );
    assert.equal(gh.issues.length, 2);
    assert.equal(
      gh.issues[0].title,
      "[error] webcontent: WebContent process crashed",
    );
    assert.deepEqual(gh.issues[0].labels, ["error"]);
    assert.match(gh.issues[0].body, /Events \(2\)/);
    assert.deepEqual(JSON.parse(env.kv.get("error:ab")), { issue: 1 });
    const writes = env.writes;

    await post(errors("100", ev("ab")));
    await post(errors("100", ev("ab", "again", "2026-10-29T13:00:00Z")));
    assert.equal(gh.issues.length, 2);
    assert.equal(gh.comments.length, 0);
    assert.equal(env.writes, writes);
  });

  test("a failed KV write leaves a filed report filed", async () => {
    env.kvFull = true;
    assert.equal((await post(errors("100", ev("ab")))).status, 201);
    assert.equal((await post(feedback())).status, 201);
    assert.equal(gh.issues.length, 2);
  });

  test("a new build comments once and reopens an issue closed as completed", async () => {
    await post(errors("100", ev("ab")));
    Object.assign(gh.issues[0], { state: "closed", state_reason: "completed" });

    await post(errors("101", ev("ab")));
    await post(errors("101", ev("ab")));
    assert.equal(gh.comments.length, 1);
    assert.equal(gh.comments[0].issue, 1);
    assert.match(
      gh.comments[0].body,
      /^Build ` 101 ` hits this, so it is open again\.\n/,
    );
    assert.equal(gh.issues[0].state, "open");
    assert.deepEqual(JSON.parse(env.kv.get("error:ab")), { issue: 1 });
  });

  test("an issue closed as not planned gets the comment but stays closed", async () => {
    await post(errors("100", ev("ab")));
    Object.assign(gh.issues[0], {
      state: "closed",
      state_reason: "not_planned",
    });
    await post(errors("101", ev("ab")));
    assert.equal(gh.comments.length, 1);
    assert.match(gh.comments[0].body, /^Build ` 101 ` hits this\.\n/);
    assert.equal(gh.issues[0].state, "closed");
    assert.ok(!gh.calls.some((c) => c.method === "PATCH"));
  });

  test("a released build from before the fix is counted and leaves the issue closed", async () => {
    await post(released(errors("100", ev("ab")), "0698e2b3"));
    closeWithFix(1, "93791f98");
    await post(released(errors("101", ev("ab")), "4b732a64"));
    const [, note] = gh.comments;
    assert.match(note.body, /^Build ` 101 ` hits this, from before the fix\.\n/);
    assert.equal(gh.issues[0].state, "closed");
    assert.ok(!gh.calls.some((c) => c.method === "PATCH"));
  });

  test("a report giving a fixed build's id with an older commit can't mute that build", async () => {
    await post(released(errors("100", ev("ab")), "0698e2b3"));
    closeWithFix(1, "93791f98");
    await post(released(errors("103", ev("ab")), "4b732a64"));
    await post(released(errors("103", ev("ab")), "4b732a64"));
    assert.equal(gh.issues[0].state, "closed");
    assert.equal(gh.comments.length, 2);
    await post(released(errors("103", ev("ab")), "93791f98"));
    assert.equal(gh.issues[0].state, "open");
  });

  test("a released build at or after the fix reopens the issue", async () => {
    for (const commit of ["93791f98", "A5F01C22"]) {
      await post(released(errors("100", ev("ab")), "0698e2b3"));
      closeWithFix(1, "93791f98");
      await post(released(errors(commit, ev("ab")), commit));
      assert.equal(gh.issues[0].state, "open", commit);
    }
  });

  test("a build it can't place reopens as before", async () => {
    const cases = {
      "a build not in the released list": (r) => released(r, "deadbeef"),
      "a build without a commit": (r) => r,
      "no marker": (r, n) => (gh.comments.length = 0, released(r, "4b732a64")),
      "a marker naming no released build": (r) => (
        gh.comments[0].body = "Fixed in 1234abcd", released(r, "4b732a64")),
      "a marker from before the last close": (r) => (
        gh.comments[0].updated_at = "2026-12-01T00:00:00Z", released(r, "4b732a64")),
      "no released list": (r) => (env.kv.delete("released"), released(r, "4b732a64")),
      "a failed comment read": (r) => (
        gh.refuse = (m, p) => m === "GET" && p.includes("/comments"),
        released(r, "4b732a64")),
    };
    env.ADDRESS_LIMITER = limiter(100);
    let build = 101;
    for (const [name, report] of Object.entries(cases)) {
      await post(released(errors("100", ev(name.length.toString(16))), "0698e2b3"));
      const n = gh.issues.length;
      gh.comments.length = 0;
      closeWithFix(n, "93791f98");
      await post(report(errors(String(build++), ev(name.length.toString(16))), n));
      gh.refuse = () => false;
      assert.equal(gh.issues[n - 1].state, "open", name);
    }
  });

  test("only a comment opening with the marker counts, the latest since the close", async () => {
    await post(released(errors("100", ev("ab")), "0698e2b3"));
    closeWithFix(1, "4b732a64");
    gh.comments.push(
      { issue: 1, body: "Build ` 9 ` hits this.\n\nFixed in 4b732a64", updated_at: "2026-12-10T21:00:00Z" },
      { issue: 1, body: "Fixed in a5f01c22", updated_at: "2026-12-10T21:00:00Z" },
    );
    await post(released(errors("101", ev("ab")), "93791f98"));
    assert.equal(gh.issues[0].state, "closed");

    closeWithFix(1, "4b732a64");
    gh.comments.push({ issue: 1, body: "Build ` 9 ` hits this.\n\nFixed in a5f01c22", updated_at: "2026-12-10T21:00:00Z" });
    await post(released(errors("102", ev("ab")), "93791f98"));
    assert.equal(gh.issues[0].state, "open");
  });

  test("a report reaching twelve closed issues stays within 50 GitHub calls", async () => {
    const events = Array.from({ length: 12 }, (_, i) => ev(i.toString(16).padStart(2, "0")));
    await post(released(errors("100", ...events), "0698e2b3"));
    for (let n = 1; n <= 12; n++) closeWithFix(n, "4b732a64");
    gh.calls.length = 0;
    await post(released(errors("101", ...events), "a5f01c22"));
    assert.ok(gh.issues.every((i) => i.state === "open"));
    assert.ok(gh.calls.length <= 50, `${gh.calls.length} calls`);
  });

  test("a deleted issue is replaced by a new one", async () => {
    await post(errors("100", ev("ab")));
    env.kv.set("error:ab", JSON.stringify({ issue: 99 }));
    await post(errors("101", ev("ab")));
    assert.equal(gh.issues.length, 2);
    assert.equal(JSON.parse(env.kv.get("error:ab")).issue, 2);
  });

  test("crashes group apart from errors and carry their payload", async () => {
    await post(crashReport("100", "ab"));
    await post(errors("100", ev("ab")));
    assert.equal(gh.issues.length, 2);
    const [crash] = gh.issues;
    assert.equal(crash.title, "[crash] EXC_BAD_ACCESS in TabManager.select");
    assert.deepEqual(crash.labels, ["crash"]);
    assert.match(
      crash.body,
      /<summary>Crash report<\/summary>\n\n```json\n\{\n  "callStackTree"/,
    );
    await post(crashReport("100", "ab"));
    assert.equal(gh.comments.length, 0);
    assert.deepEqual(JSON.parse(env.kv.get("crash:ab")), { issue: 1 });
  });

  test("a crash's exception reason survives a call stack that fills the cut", async () => {
    const report = crashReport("100");
    report.crashes[0].payload = {
      callStackTree: { frames: Array.from({ length: 20000 }, (_, i) => `frame ${i}`) },
      diagnosticMetaData: { exceptionReason: { exceptionName: "NSGenericException" } },
    };
    await post(report);
    assert.match(gh.issues[0].body, /"exceptionName": "NSGenericException"/);
  });

  test("a huge crash payload is cut to fit an issue body", async () => {
    const report = crashReport("100");
    report.crashes[0].payload = {
      frames: Array.from({ length: 20000 }, (_, i) => `frame ${i}`),
    };
    report.diagnostics = Object.fromEntries(
      Array.from({ length: 900 }, (_, i) => [`k${i}`, "v".repeat(20)]),
    );
    await post(report);
    const { body } = gh.issues[0];
    assert.ok(body.length < 65536, `${body.length}`);
    assert.match(body, /the rest is cut/);
  });

  test("a deep stack is shown down to what fits the issue", async () => {
    const report = crashReport("100");
    let frame = { binaryName: "Artemis", offsetIntoBinaryTextSegment: 1 };
    for (let i = 0; i < 2000; i++)
      frame = {
        binaryName: "AppKit",
        offsetIntoBinaryTextSegment: i,
        subFrames: [frame],
      };
    report.crashes[0].payload = { callStackTree: { callStacks: [frame] } };
    report.diagnostics = {
      deep: JSON.parse("[".repeat(3000) + "]".repeat(3000)),
    };
    assert.equal((await post(report)).status, 201);
    const { body } = gh.issues[0];
    assert.ok(body.length < 65536, `${body.length}`);
    assert.match(body, /"subFrames": \[\n/);
    assert.match(body, /the rest is cut/);
  });

  test("the crashed thread's frames lead, one per line", async () => {
    const report = crashReport("100");
    let frame = { binaryName: "Artemis", offsetIntoBinaryTextSegment: 7 };
    for (let i = 0; i < 3; i++)
      frame = { binaryName: "AppKit", offsetIntoBinaryTextSegment: i, subFrames: [frame] };
    report.crashes[0].payload = {
      callStackTree: {
        callStacks: [
          { threadAttributed: false, callStackRootFrames: [{ binaryName: "Other", offsetIntoBinaryTextSegment: 9 }] },
          { threadAttributed: true, callStackRootFrames: [frame] },
        ],
      },
    };
    assert.equal((await post(report)).status, 201);
    const { body } = gh.issues[0];
    assert.match(body, /<summary>Crashed thread<\/summary>\n\n```\nAppKit \+2\nAppKit \+1\nAppKit \+0\nArtemis \+7\n```/);
    assert.ok(body.indexOf("Crashed thread") < body.indexOf("Crash report"));
  });

  // a hang is marked per-thread but sampled like CPU and disk writes: outermost frame first
  for (const [summary, perThread] of [
    ["cpu exception: 90 secs", false],
    ["hang: 2 secs", true],
  ])
    test(`a ${summary.split(":")[0]} shows its heaviest path down to the innermost frames`, async () => {
      const report = crashReport("100");
      const chain = (name, depth, samples, leaf) => {
        let frame = { binaryName: leaf, offsetIntoBinaryTextSegment: 1, sampleCount: samples };
        for (let i = 0; i < depth; i++)
          frame = {
            binaryName: name,
            offsetIntoBinaryTextSegment: i,
            sampleCount: samples,
            subFrames: [frame],
          };
        return frame;
      };
      const busy = chain("SwiftUI", 120, 9, "Hot");
      const idle = chain("AppKit", 3, 2, "Cold");
      report.crashes[0].summary = summary;
      report.crashes[0].payload = {
        callStackTree: {
          callStackPerThread: perThread,
          callStacks: [
            { callStackRootFrames: [chain("Other", 2, 3, "Elsewhere")] },
            {
              threadAttributed: perThread,
              callStackRootFrames: [
                { binaryName: "dyld", offsetIntoBinaryTextSegment: 5, sampleCount: 11, subFrames: [idle, busy] },
              ],
            },
          ],
        },
      };
      assert.equal((await post(report)).status, 201);
      const { body } = gh.issues[0];
      const shown = body
        .match(/<summary>Heaviest path<\/summary>\n\n```\n([^`]*)```/)?.[1]
        .trim()
        .split("\n");
      assert.equal(shown?.length, 100);
      assert.equal(shown.at(-1), "Hot +1");
      assert.ok(!body.includes("Crashed thread"));
    });

  test("a cpu exception weighs every branch holding 1% of its samples, and its report still parses", async () => {
    const report = crashReport("100");
    const chain = (name, depth, samples, leaf) => {
      let frame = { binaryName: leaf, binaryUUID: `${leaf}-uuid`, offsetIntoBinaryTextSegment: 1, sampleCount: samples };
      for (let i = 0; i < depth; i++)
        frame = { binaryName: name, offsetIntoBinaryTextSegment: i, sampleCount: samples, subFrames: [frame] };
      return frame;
    };
    report.crashes[0].summary = "cpu exception: 90 secs";
    report.crashes[0].payload = {
      diagnosticMetaData: { appVersion: "1.2" },
      callStackTree: {
        callStacks: [
          {
            callStackRootFrames: [
              {
                binaryName: "dyld",
                offsetIntoBinaryTextSegment: 5,
                sampleCount: 200,
                subFrames: [chain("SwiftUI", 400, 150, "Hot"), chain("AppKit", 3, 49, "Warm"), chain("Foundation", 2, 1, "Cold")],
              },
            ],
          },
          { callStackRootFrames: [chain("Idle", 2, 1, "Idle")] },
          { callStackRootFrames: [{ binaryName: "x\n0 99 Forged +1", binaryUUID: { toString: 1 }, offsetIntoBinaryTextSegment: 2, sampleCount: 3 }] },
        ],
      },
    };
    assert.equal((await post(report)).status, 201);
    const { body } = gh.issues[0];
    assert.ok(body.length < 65536, `${body.length}`);
    const tree = body.match(/<summary>Call tree<\/summary>\n\n```\n([^`]*)```/)?.[1] ?? "";
    assert.match(tree, /^Hot Hot-uuid$/m);
    assert.match(tree, /^thread 0: 200 samples$/m);
    assert.match(tree, /^4 49 Warm \+1$/m);
    assert.ok(!tree.includes("Cold") && !tree.includes("thread 1"));
    assert.match(tree, /^0 3 x 0 99 Forged \+1 \+2$/m);
    assert.match(tree, /^x 0 99 Forged \+1 \?$/m);
    const json = body.match(/<summary>Crash report<\/summary>\n\n```json\n([^`]*)\n```/)?.[1];
    assert.equal(JSON.parse(json).callStackTree, undefined);
  });

  test("a sampled tree without sample counts stays in the report", async () => {
    const report = crashReport("100");
    report.crashes[0].summary = "hang: 2 secs";
    report.crashes[0].payload = { callStackTree: { callStacks: [{ callStackRootFrames: [{ binaryName: "AppKit" }] }] } };
    assert.equal((await post(report)).status, 201);
    const { body } = gh.issues[0];
    assert.ok(!body.includes("Call tree"));
    assert.match(body, /"callStackTree"/);
  });

  test("a stack of odd frames is still filed, its fields on one line each", async () => {
    const report = crashReport("100");
    const odd = { toString: 1 };
    report.crashes[0].payload = {
      callStackTree: {
        callStacks: [
          null,
          {
            threadAttributed: true,
            callStackRootFrames: [{ binaryName: "a\nArtemis +1", offsetIntoBinaryTextSegment: odd, sampleCount: odd, subFrames: [7] }],
          },
        ],
      },
    };
    assert.equal((await post(report)).status, 201);
    assert.match(gh.issues[0].body, /<summary>Crashed thread<\/summary>\n\n```\na Artemis \+1 \+\?\n\? \+\?\n```/);
  });

  test("at most twelve signatures are filed per report", async () => {
    const events = Array.from({ length: 20 }, (_, i) =>
      ev(i.toString(16).padStart(2, "0")),
    );
    await post(errors("100", ...events));
    assert.equal(gh.issues.length, 12);
  });
});
