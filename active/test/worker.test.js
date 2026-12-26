// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { mkdtempSync, readdirSync, readFileSync, rmSync } from "node:fs";
import { request } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { after, before, beforeEach, describe, test } from "node:test";
import { starts } from "../src/starts.js";

const PORT = 48231;
const ROOT = join(import.meta.dirname, "..");
const state = mkdtempSync(join(tmpdir(), "active-"));
// a home of its own, so wrangler finds no sign-in
const env = {
  ...process.env,
  HOME: state,
  XDG_CONFIG_HOME: state,
  WRANGLER_SEND_METRICS: "false",
  CI: "1",
};
for (const name of Object.keys(env))
  if (/^(CLOUDFLARE|CF)_/.test(name)) delete env[name];
// wrangler dev's own trace store keeps headers, and it looks up this machine's location; a deployed Worker has neither
Object.assign(env, { X_LOCAL_OBSERVABILITY: "false", CLOUDFLARE_CF_FETCH_ENABLED: "false" });
const WRANGLER = process.env.WRANGLER ?? "wrangler";
const wrangler = (...args) =>
  execFileSync(WRANGLER, [...args, "--local", "--persist-to", state], {
    cwd: ROOT,
    env,
    encoding: "utf8",
    stdio: ["ignore", "pipe", "pipe"],
  });
const query = (sql) =>
  JSON.parse(
    wrangler("d1", "execute", "artemis-active", "--json", "--command", sql),
  )[0].results;

const PING = {
  version: "1.2.0",
  channel: "beta",
  firstThisWeek: false,
  firstThisMonth: false,
};
let host = 0;
// every request comes from a new address unless it names one
const send = (body, { headers = {}, method = "POST", path = "/v1/active", from } = {}) =>
  new Promise((resolve, reject) => {
    const text = typeof body === "string" ? body : JSON.stringify(body);
    const call = request(
      {
        port: PORT,
        host: "127.0.0.1",
        method,
        path,
        headers: {
          "content-type": "application/json",
          "content-length": Buffer.byteLength(text),
          "cf-connecting-ip": from ?? `198.51.100.${++host}`,
          ...headers,
        },
      },
      (reply) => {
        let said = "";
        reply.on("data", (part) => (said += part));
        reply.on("end", () => resolve({ status: reply.statusCode, said, headers: reply.headers }));
      },
    );
    call.on("error", reject);
    call.end(text);
  });
const status = async (...args) => (await send(...args)).status;

let server, output = "";
before(async () => {
  wrangler("d1", "migrations", "apply", "artemis-active");
  server = spawn(
    WRANGLER,
    ["dev", "--local", "--port", String(PORT), "--persist-to", state],
    { cwd: ROOT, env, stdio: ["ignore", "pipe", "pipe"], detached: true },
  );
  await new Promise((resolve, reject) => {
    const hear = (part) => {
      output += part;
      if (output.includes("Ready on")) resolve();
    };
    server.stdout.on("data", hear);
    server.stderr.on("data", hear);
    server.on("exit", () => reject(new Error(output)));
  });
});
after(() => {
  process.kill(-server.pid);
  rmSync(state, { recursive: true, force: true });
});

test("days, weeks and months are UTC's, and weeks start on Monday", () => {
  const at = (text) => Object.values(starts(new Date(text))).join(" ");
  assert.equal(at("2026-12-23T23:59:59Z"), "2026-12-23 2026-12-21 2026-12-01");
  assert.equal(at("2026-12-27T23:59:59Z"), "2026-12-27 2026-12-21 2026-12-01");
  assert.equal(at("2026-12-28T00:00:00Z"), "2026-12-28 2026-12-28 2026-12-01");
  assert.equal(at("2027-01-01T00:00:00Z"), "2027-01-01 2026-12-28 2027-01-01");
  assert.equal(at("2027-01-01T00:30:00+01:00"), "2026-12-31 2026-12-28 2026-12-01");
});

describe("the server", () => {
  beforeEach(() => void query("DELETE FROM counts"));
  const rows = () => query("SELECT * FROM counts ORDER BY period, version, channel");

  test("counts a day, and a week and month only when they are firsts", async () => {
    const now = starts(new Date());
    const first = await send({ ...PING, firstThisWeek: true, firstThisMonth: true });
    assert.equal(first.status, 204);
    assert.equal(first.said, "");
    assert.equal(await status(PING), 204);
    assert.equal(await status({ ...PING, firstThisWeek: true }), 204);
    assert.equal(await status({ ...PING, channel: "release", version: "1.10.0" }), 204);
    const of = (period, macs, version = "1.2.0", channel = "beta") =>
      ({ period, start: now[period], version, channel, macs });
    assert.deepEqual(rows(), [of("day", 1, "1.10.0", "release"), of("day", 3), of("month", 1), of("week", 2)]);
  });

  test("a hundred at once are all counted", async () => {
    const all = await Promise.all(Array.from({ length: 100 }, () => status(PING)));
    assert.deepEqual([...new Set(all)], [204]);
    assert.equal(rows()[0].macs, 100);
  });

  test("refuses anything but the four fields", async () => {
    const { version, ...missing } = PING;
    const bad = [
      "", "null", "[]", "1", '"x"', "{", missing,
      { ...PING, id: "x" },
      { ...PING, firstThisWeek: 1 },
      { ...PING, firstThisMonth: "true" },
      ...["Beta", "dev", "", null, ["beta"], "beta "].map((channel) => ({ ...PING, channel })),
      ...["1.2", "1.2.0.1", "01.2.0", "1.2.0 ", "1.2.0\n", "1.2.0-beta", "100.0.0", "", 1, null, ["1.2.0"], "１.2.0"]
        .map((version) => ({ ...PING, version })),
    ];
    for (const body of bad) assert.equal(await status(body), 400, JSON.stringify(body));
    assert.deepEqual(rows(), []);
  });

  test("refuses every other address, method, type and size", async () => {
    assert.equal(await status(PING, { path: "/" }), 404);
    assert.equal(await status(PING, { path: "/v1/active/" }), 404);
    for (const method of ["GET", "PUT", "DELETE", "OPTIONS"])
      assert.equal(await status("", { method }), 405, method);
    assert.equal(await status(PING, { headers: { "content-type": "text/plain" } }), 415);
    assert.equal(await status(JSON.stringify(PING) + " ".repeat(300)), 413);
    assert.deepEqual(rows(), []);
  });

  test("a web page's preflight is refused, so a site can't make its visitors count", async () => {
    const reply = await send("", {
      method: "OPTIONS",
      headers: {
        origin: "https://example.com",
        "access-control-request-method": "POST",
        "access-control-request-headers": "content-type",
      },
    });
    assert.equal(reply.status, 405);
    assert.equal(reply.headers["access-control-allow-origin"], undefined);
  });

  test("one address is held to 5 a minute, a whole IPv6 /64 as one", async () => {
    for (const [first, second] of [["203.0.113.1", "203.0.113.1"], ["2001:db8:1:2::1", "2001:db8:1:2:ffff::9"]]) {
      const all = [];
      for (let i = 0; i < 12; i++) all.push(await status(PING, { from: i % 2 ? second : first }));
      // the limiter's minute can turn over once on the way
      const counted = all.filter((each) => each === 204).length;
      assert.ok(counted >= 5 && counted <= 10 && all.includes(429), all.join());
    }
    assert.equal(await status(PING, { from: "2001:db8:1:3::1" }), 204);
  });

  test("keeps nothing about the sender", async () => {
    const mark = "leakprobe", address = "192.0.2.77";
    assert.equal(
      await status(PING, {
        from: address,
        headers: { "user-agent": mark, cookie: `a=${mark}`, "accept-language": mark, referer: `https://${mark}.example/` },
      }),
      204,
    );
    assert.deepEqual(Object.keys(rows()[0]).sort(), ["channel", "macs", "period", "start", "version"]);
    assert.deepEqual(
      query("SELECT name FROM sqlite_schema WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE '_cf_%'").map((each) => each.name).sort(),
      ["counts", "d1_migrations"],
    );
    const files = readdirSync(state, { recursive: true, withFileTypes: true }).filter((each) => each.isFile());
    assert.ok(files.some((each) => each.name.includes("sqlite")));
    for (const file of files) {
      const held = readFileSync(join(file.parentPath, file.name));
      for (const word of [mark, address]) assert.ok(!held.includes(word), `${file.name} holds ${word}`);
    }
    for (const word of [mark, address]) assert.ok(!output.includes(word), `the log holds ${word}`);
  });

  test("a count that can't be saved is refused whole, to be tried again", async () => {
    query("CREATE TRIGGER fail BEFORE INSERT ON counts WHEN NEW.period = 'month' BEGIN SELECT RAISE(ABORT, 'no'); END");
    assert.equal(await status({ ...PING, firstThisMonth: true }), 503);
    assert.deepEqual(rows(), []);
    query("DROP TRIGGER fail");
    assert.equal(await status({ ...PING, firstThisMonth: true }), 204);
    assert.equal(rows().length, 2);
  });
});
