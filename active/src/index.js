// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import { starts } from "./starts.js";

const CHANNELS = ["release", "beta", "nightly"];
const VERSION = /^(0|[1-9]\d?)\.(0|[1-9]\d?)\.(0|[1-9]\d?)$/;
const MAX_BYTES = 256;

const reply = (status, headers) => new Response(null, { status, headers });

export default {
  async fetch(request, env) {
    if (new URL(request.url).pathname !== "/v1/active") return reply(404);
    if (request.method !== "POST") return reply(405, { allow: "POST" });
    // a web page can only send this type after a preflight, which the line above refuses
    if (request.headers.get("content-type") !== "application/json")
      return reply(415);
    const length = request.headers.get("content-length");
    if (!length) return reply(411);
    if (!(Number(length) <= MAX_BYTES)) return reply(413);

    const key = await bucket(request.headers.get("cf-connecting-ip") ?? "");
    if (!(await env.ADDRESS_LIMITER.limit({ key })).success)
      return reply(429, { "retry-after": "60" });

    const ping = await request.json().catch(() => null);
    if (!isPing(ping)) return reply(400);

    const { day, week, month } = starts(new Date());
    const periods = [["day", day]];
    if (ping.firstThisWeek) periods.push(["week", week]);
    if (ping.firstThisMonth) periods.push(["month", month]);
    const add = env.DB.prepare(
      `INSERT INTO counts (period, start, version, channel, macs) VALUES (?, ?, ?, ?, 1)
       ON CONFLICT DO UPDATE SET macs = macs + 1`,
    );
    try {
      // one transaction, so a Mac that tries again after a failure is still counted once
      await env.DB.batch(
        periods.map((each) => add.bind(...each, ping.version, ping.channel)),
      );
    } catch {
      return reply(503);
    }
    return reply(204);
  },
};

/** exactly the four fields, each of its own type */
function isPing(ping) {
  return (
    ping !== null &&
    typeof ping === "object" &&
    Object.keys(ping).sort().join() ===
      "channel,firstThisMonth,firstThisWeek,version" &&
    typeof ping.version === "string" &&
    VERSION.test(ping.version) &&
    CHANNELS.includes(ping.channel) &&
    typeof ping.firstThisWeek === "boolean" &&
    typeof ping.firstThisMonth === "boolean"
  );
}

/** one of 65,536 numbers for an address: enough to slow a flood, too few to lead back to the address */
async function bucket(address) {
  const bytes = new TextEncoder().encode(sender(address));
  const hash = await crypto.subtle.digest("SHA-256", bytes);
  return String(new DataView(hash).getUint16(0));
}

// an IPv6 host is handed a whole /64, so that counts as one address; one
// ending in an IPv4 address is kept whole
function sender(ip) {
  if (!ip.includes(":") || ip.includes(".")) return ip;
  const [head, tail] = ip.toLowerCase().split("::");
  const groups = head ? head.split(":") : [];
  if (tail !== undefined) {
    const rest = tail ? tail.split(":") : [];
    const zeros = Math.max(0, 8 - groups.length - rest.length);
    groups.push(...Array(zeros).fill("0"), ...rest);
  }
  return groups
    .slice(0, 4)
    .map((g) => g.replace(/^0+(?=.)/, ""))
    .join(":");
}
