import { test } from "node:test";
import assert from "node:assert/strict";
import { setup, device, DAY } from "./helpers.js";
import { sha256Hex } from "../src/crypto.js";
import { runJob, EXPIRED_WEB_SESSIONS } from "../src/job.js";

async function twoPeople() {
  const s = setup();
  s.google.person("ann", "ann-sub", "ann@example.com");
  s.google.person("bob", "bob-sub", "bob@example.com");
  const phone = (await s.signIn("ann", device("phone-ann-0001"))).json.session;
  const mac = (await s.signIn("ann", device("mac-ann-00001", { platform: "mac" }))).json.session;
  const bob = (await s.signIn("bob", device("phone-bob-0001"))).json.session;
  return { s, phone, mac, bob };
}

test("sign out: DELETE /v1/session ends this session on the server, and only this one", async () => {
  const { s, phone, mac, bob } = await twoPeople();
  assert.equal((await s.call("DELETE", "/v1/session", { session: phone })).status, 204);
  const after = await s.call("GET", "/v1/account", { session: phone });
  assert.deepEqual([after.status, after.json], [401, { error: "signed_out", deleted: true }],
    "a device still holding the token is told to stay signed out, not to sign straight back in");
  assert.equal(await s.count("sessions", "token_hash = ?", await sha256Hex(phone)), 0);
  assert.equal((await s.call("GET", "/v1/account", { session: mac })).status, 200);
  assert.equal((await s.call("GET", "/v1/account", { session: bob })).status, 200);
  assert.equal((await s.call("DELETE", "/v1/session", { session: phone })).status, 401, "a second sign-out with the same token is refused");
  assert.equal((await s.call("DELETE", "/v1/session")).status, 401);
  assert.equal(await s.count("accounts"), 2, "signing out keeps the account");
  const again = (await s.signIn("ann", device("phone-ann-0001"))).json.session;
  assert.equal((await s.call("GET", "/v1/account", { session: again })).status, 200, "signing in on purpose works again");
});

test("sign out everywhere ends every app and web session of the account, not another account's", async () => {
  const { s, phone, mac, bob } = await twoPeople();
  const accountOf = async (token) => (await s.db.first("SELECT account_id FROM sessions WHERE token_hash = ?", await sha256Hex(token))).account_id;
  const web = async (account, hash) => s.db.run(
    "INSERT INTO sessions (token_hash, account_id, kind, created_at, last_used_at) VALUES (?, ?, 'web', ?, ?)", hash, account, Date.now(), Date.now());
  await web(await accountOf(phone), "a".repeat(64));
  await web(await accountOf(bob), "b".repeat(64));
  const r = await s.call("DELETE", "/v1/session", { session: phone, body: { everywhere: true } });
  assert.equal(r.status, 204);
  assert.equal((await s.call("GET", "/v1/account", { session: phone })).status, 401);
  assert.deepEqual((await s.call("GET", "/v1/account", { session: mac })).json, { error: "signed_out", deleted: true },
    "the account's other devices stay signed out too");
  assert.equal((await s.call("GET", "/v1/account", { session: bob })).status, 200);
  assert.equal(await s.db.first("SELECT 1 AS x FROM sessions WHERE token_hash = ?", "a".repeat(64)), null, "the account's web session ended");
  assert.ok(await s.db.first("SELECT 1 AS x FROM sessions WHERE token_hash = ?", "b".repeat(64)), "another account's web session stays");
});

test("sign out refuses a body it can't read and changes nothing", async () => {
  const { s, phone } = await twoPeople();
  assert.equal((await s.call("DELETE", "/v1/session", { session: phone, body: "{not json" })).status, 400);
  assert.equal((await s.call("DELETE", "/v1/session", { session: phone, body: "x".repeat(2048) })).status, 413);
  assert.equal((await s.call("GET", "/v1/account", { session: phone })).status, 200);
  assert.equal((await s.call("DELETE", "/v1/session", { session: phone, body: { everywhere: false } })).status, 204);
  assert.equal((await s.call("GET", "/v1/account", { session: phone })).status, 401);
});

test("the job deletes web sessions past their 30 days and handoffs never redeemed; live ones stay", async () => {
  const { s, phone } = await twoPeople();
  const account = (await s.db.first("SELECT account_id FROM sessions WHERE token_hash = ?", await sha256Hex(phone))).account_id;
  const row = (hash, kind, age) => s.db.run(
    "INSERT INTO sessions (token_hash, account_id, kind, created_at, last_used_at) VALUES (?, ?, ?, ?, ?)", hash, account, kind, s.now() - age, s.now());
  await row("web-old", "web", 30 * DAY + 1);
  await row("web-new", "web", 29 * DAY);
  await row("handoff-old", "web-handoff", 61_000);
  await row("handoff-new", "web-handoff", 10_000);
  await row("person-old", "person", 40 * DAY);   // a person session's end is its own rule, not age
  await runJob(s.deps);
  const left = (await s.db.all("SELECT token_hash FROM sessions WHERE token_hash IN ('web-old', 'web-new', 'handoff-old', 'handoff-new', 'person-old') ORDER BY token_hash")).map((r) => r.token_hash);
  assert.deepEqual(left, ["handoff-new", "person-old", "web-new"]);
});

test("the expired web session sweep reads an index range, never the sessions table", async () => {
  const s = setup();
  const plan = (await s.db.all("EXPLAIN QUERY PLAN " + EXPIRED_WEB_SESSIONS, 1, 1)).map((r) => r.detail).join("\n");
  assert.match(plan, /sessions_kind_created \(kind=\? AND created_at<\?\)/);
  assert.doesNotMatch(plan, /SCAN/);
});
