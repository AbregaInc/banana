import { test } from "node:test";
import assert from "node:assert/strict";
import { setup, device, pushToken, TOKEN_KEY, DAY } from "./helpers.js";
import { createVault, sha256Hex } from "../src/crypto.js";
import { runJob } from "../src/job.js";

test("health, unknown routes, signed-out calls", async () => {
  const s = setup();
  const health = await s.call("GET", "/v1/health");
  assert.deepEqual([health.status, health.text], [200, "ok"]);
  assert.equal((await s.call("GET", "/nope")).status, 404);
  assert.equal((await s.call("GET", "/v1/google")).status, 404);
  for (const [method, path] of [["GET", "/v1/account"], ["PUT", "/v1/devices/phone-0001"], ["PUT", "/v1/google/calendars"]]) {
    const r = await s.call(method, path, method === "GET" ? {} : { body: {} });
    assert.deepEqual([r.status, r.json], [401, { error: "signed_out" }], `${method} ${path}`);
  }
  assert.equal((await s.call("GET", "/v1/account", { session: "unknown-session-token-0000000000" })).status, 401);
});

test("sign-in makes an account and a session", async () => {
  const s = setup();
  s.google.person("c1", "sub-1", "Ann@Example.com");
  const r = await s.signIn("c1", device("phone-0001", { push: pushToken(1) }));
  assert.equal(r.status, 200);
  assert.match(r.json.session, /^[A-Za-z0-9_-]{43}$/);
  assert.deepEqual(r.json.account, { id: r.json.account.id, google: [{ email: "ann@example.com", status: "ok", watching: 0, access: true, capabilities: { calendarRead: true, calendarWrite: true, calendarList: true, mailRead: false, mailModify: false, mailSend: false }, permissionScopes: { calendar: ["email", "https://www.googleapis.com/auth/calendar", "openid"], mail: ["email", "https://www.googleapis.com/auth/calendar", "openid"] } }], devices: 1, featureAccess: { version: 1, issuedAt: s.deps.now(), expiresAt: s.deps.now() + 15 * 60 * 1000, enabled: [] }, seeded: [], flipped: false, icloud: "keep" });
  // Only the session's hash is kept.
  const row = await s.db.first("SELECT * FROM sessions");
  assert.equal(row.token_hash, await sha256Hex(r.json.session));
  assert.equal(row.account_id, r.json.account.id);
  const me = await s.call("GET", "/v1/account", { session: r.json.session });
  assert.deepEqual(me.json, r.json.account);
  assert.deepEqual((await s.db.all("SELECT action FROM audit")).map((a) => a.action), ["link"]);
});

test("a second Google account on a signed-in device links to the same account", async () => {
  const s = setup();
  s.google.person("c1", "sub-1", "ann@example.com");
  s.google.person("c2", "sub-2", "ann@work.example");
  const first = await s.signIn("c1", device("phone-0001"));
  const second = await s.signIn("c2", device("phone-0001"), first.json.session);
  assert.equal(second.status, 200);
  assert.equal(second.json.session, undefined);
  assert.equal(second.json.account.id, first.json.account.id);
  assert.deepEqual(second.json.account.google.map((g) => g.email), ["ann@example.com", "ann@work.example"]);
  assert.equal(await s.count("accounts"), 1);
});

test("the same Google account from a signed-out device finds the same account", async () => {
  const s = setup();
  s.google.person("c1", "sub-1", "ann@example.com");
  const phone = await s.signIn("c1", device("phone-0001"));
  const mac = await s.signIn("c1", device("mac-00000001", { platform: "mac" }));
  assert.equal(mac.json.account.id, phone.json.account.id);
  assert.notEqual(mac.json.session, phone.json.session);
  assert.equal(mac.json.account.devices, 2);
  assert.equal(await s.count("accounts"), 1);
  assert.equal(await s.count("sessions"), 2);
});

test("a Google account that belongs to another account: 409", async () => {
  const s = setup();
  s.google.person("c1", "sub-1", "ann@example.com");
  s.google.person("c2", "sub-2", "bob@example.com");
  const ann = await s.signIn("c1", device("phone-0001"));
  await s.signIn("c2", device("phone-0002"));
  const r = await s.signIn("c2", device("phone-0001"), ann.json.session);
  assert.deepEqual([r.status, r.json], [409, { error: "other_account" }]);
  assert.equal((await s.db.first("SELECT account_id FROM google_links WHERE sub = 'sub-2'")).account_id === ann.json.account.id, false);
});

test("Google refuses the code: 401 google_refused, nothing made", async () => {
  const s = setup();
  const r = await s.signIn("not-a-code", device("phone-0001"));
  assert.deepEqual([r.status, r.json], [401, { error: "google_refused" }]);
  assert.equal(await s.count("accounts"), 0);
});

test("a bad device is refused before Google is asked", async () => {
  const s = setup();
  s.google.person("c1", "sub-1", "ann@example.com");
  for (const bad of [device("short"), device("phone-0001", { platform: "android" }), device("phone-0001", { push: "xyz" }),
                     device("phone-0001", { pushEnv: "staging" }), device("phone-0001", { bundle: "a b" }), null]) {
    assert.equal((await s.signIn("c1", bad)).status, 400);
  }
  assert.equal((await s.call("POST", "/v1/google", { body: { device: device("phone-0001") } })).status, 400);
  assert.equal(s.google.calls.exchange, 0);
});

test("the refresh token is stored sealed, and only opens on its own row", async () => {
  const s = setup();
  s.google.person("c1", "sub-1", "ann@example.com", "1//plain-refresh-token");
  await s.signIn("c1", device("phone-0001"));
  const { refresh_token: stored } = await s.db.first("SELECT refresh_token FROM google_links WHERE sub = 'sub-1'");
  assert.match(stored, /^v1\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/);
  assert.ok(!stored.includes("plain-refresh-token"));
  const vault = createVault(TOKEN_KEY, s.deps.random);
  assert.equal(await vault.open("sub-1", stored), "1//plain-refresh-token");
  await assert.rejects(vault.open("sub-2", stored));
});

test("devices: upsert, move between accounts, delete only your own", async () => {
  const s = setup();
  s.google.person("c1", "sub-1", "ann@example.com");
  s.google.person("c2", "sub-2", "bob@example.com");
  const ann = (await s.signIn("c1", device("phone-0001"))).json;
  const bob = (await s.signIn("c2", device("phone-0002"))).json;

  const put = (id, session, body = { platform: "ipad", push: pushToken(3), pushEnv: "development", bundle: "app.banana.Banana" }) =>
    s.call("PUT", `/v1/devices/${id}`, { body, session });
  assert.equal((await put("ipad-0001", ann.session)).status, 204);
  assert.equal((await put("ipad-0001", ann.session)).status, 204);
  let row = await s.db.first("SELECT * FROM devices WHERE id = 'ipad-0001'");
  assert.deepEqual([row.account_id, row.platform, row.push_token, row.push_env], [ann.account.id, "ipad", pushToken(3), "development"]);
  assert.equal((await s.call("GET", "/v1/account", { session: ann.session })).json.devices, 2);
  assert.equal((await put("ipad-0001", ann.session, { platform: "ipad" })).status, 400);

  // A session cannot take another account's device row by naming its id (audit run-1: a stranger
  // knowing a device id could cut it off); the same device signing in as Bob moves it, on the record.
  assert.equal((await put("ipad-0001", bob.session)).status, 409);
  row = await s.db.first("SELECT * FROM devices WHERE id = 'ipad-0001'");
  assert.equal(row.account_id, ann.account.id);
  assert.equal((await s.signIn("c2", device("ipad-0001", { platform: "ipad", push: pushToken(3) }), bob.session)).status, 200);
  row = await s.db.first("SELECT * FROM devices WHERE id = 'ipad-0001'");
  assert.equal(row.account_id, bob.account.id);
  assert.equal(await s.count("audit", "action = 'device_moved'"), 1);

  // Ann can't delete Bob's device; Bob can.
  assert.equal((await s.call("DELETE", "/v1/devices/ipad-0001", { session: ann.session })).status, 204);
  assert.equal(await s.count("devices", "id = 'ipad-0001'"), 1);
  assert.equal((await s.call("DELETE", "/v1/devices/ipad-0001", { session: bob.session })).status, 204);
  assert.equal(await s.count("devices", "id = 'ipad-0001'"), 0);
});

test("a session's last use is written at most once a day", async () => {
  const s = setup();
  s.google.person("c1", "sub-1", "ann@example.com");
  const { session } = (await s.signIn("c1", device("phone-0001"))).json;
  const first = (await s.db.first("SELECT last_used_at FROM sessions")).last_used_at;
  s.advance(DAY / 2);
  await s.call("GET", "/v1/account", { session });
  assert.equal((await s.db.first("SELECT last_used_at FROM sessions")).last_used_at, first);
  s.advance(DAY);
  await s.call("GET", "/v1/account", { session });
  assert.equal((await s.db.first("SELECT last_used_at FROM sessions")).last_used_at, s.deps.now());
});

test("unlinking one Google account stops its watches, revokes its token, keeps the rest", async () => {
  const s = setup();
  s.google.person("c1", "sub-1", "ann@example.com");
  s.google.person("c2", "sub-2", "ann@work.example");
  const { session } = (await s.signIn("c1", device("phone-0001"))).json;
  await s.signIn("c2", device("phone-0001"), session);
  await s.call("PUT", "/v1/google/calendars", { body: { email: "ann@work.example", ids: ["work"] }, session });
  await s.settle();
  const r = await s.call("DELETE", "/v1/google", { body: { email: "Ann@Work.example" }, session });
  assert.equal(r.status, 204);
  assert.deepEqual(s.google.calls.revoke, ["refresh-sub-2"]);
  assert.equal(s.google.calls.stop.length, 1);
  assert.equal(await s.count("watches"), 0);
  assert.deepEqual((await s.call("GET", "/v1/account", { session })).json.google.map((g) => g.email), ["ann@example.com"]);
  assert.ok((await s.db.all("SELECT action FROM audit")).some((a) => a.action === "unlink"));
});

test("deleting the account removes every row and revokes every token", async () => {
  const s = setup();
  s.google.person("c1", "sub-1", "ann@example.com");
  s.google.person("c2", "sub-2", "ann@work.example");
  s.google.person("c3", "sub-3", "bob@example.com");
  const ann = (await s.signIn("c1", device("phone-0001", { push: pushToken(1) }))).json;
  await s.signIn("c2", device("mac-00000001", { platform: "mac" }), ann.session);
  const bob = (await s.signIn("c3", device("phone-0002"))).json;
  await s.call("PUT", "/v1/google/calendars", { body: { email: "ann@example.com", ids: ["primary", "family"] }, session: ann.session });
  await s.call("PUT", "/v1/google/calendars", { body: { email: "ann@work.example", ids: ["work"] }, session: ann.session });
  await s.settle();
  const usage = { platform: "iphone", channel: "appstore", version: "1.0 (60)", cohort: "2026-W42", since: 0, calendar: true, events: [{ event: "active", count: 1 }] };
  await s.call("POST", "/v1/usage", { body: usage, session: ann.session });
  await s.call("POST", "/v1/usage", { body: usage, session: bob.session });

  // A fresh sign-in with one of Ann's Google accounts (the work one) deletes it; its new token is revoked too.
  s.google.person("fresh", "sub-2", "ann@work.example", "refresh-sub-2-fresh");
  const r = await s.call("DELETE", "/v1/account", { body: { code: "fresh" }, session: ann.session });
  assert.equal(r.status, 204);
  await s.settle();
  assert.deepEqual(s.google.calls.revoke.sort(), ["refresh-sub-1", "refresh-sub-2", "refresh-sub-2-fresh"]);
  assert.equal(s.google.calls.stop.length, 3);
  const id = ann.account.id;
  for (const [table, column] of [["accounts", "id"], ["google_links", "account_id"], ["sessions", "account_id"], ["devices", "account_id"],
                                 ["watches", "account_id"], ["account_usage", "account_id"]]) {
    assert.equal(await s.count(table, `${column} = ?`, id), 0, table);
  }
  assert.deepEqual(await s.db.all("SELECT account_id, action FROM audit WHERE account_id = ?", id), [{ account_id: id, action: "delete" }]);
  // Bob and the anonymous totals are untouched; Ann's session is gone.
  assert.equal(await s.count("google_links", "sub = 'sub-3'"), 1);
  assert.equal(await s.count("account_usage", "account_id = ?", bob.account.id), 1);
  assert.equal((await s.db.first("SELECT count FROM counts")).count, 2);
  assert.equal((await s.call("GET", "/v1/account", { session: ann.session })).status, 401);
  // Signing in again with the same Google account makes a new account.
  s.google.person("c4", "sub-1", "ann@example.com");
  const again = (await s.signIn("c4", device("phone-0001"))).json;
  assert.notEqual(again.account.id, id);
});

test("deleting needs a fresh Google sign-in to that account; a session alone never deletes", async () => {
  const s = setup();
  s.google.person("c1", "sub-1", "ann@example.com");
  s.google.person("c2", "sub-2", "bob@example.com");
  const ann = (await s.signIn("c1", device("phone-0001"))).json;
  await s.signIn("c2", device("phone-0002"));
  const del = (body, session) => s.call("DELETE", "/v1/account", { body, session });

  assert.deepEqual([(await del({}, ann.session)).status, (await del({}, ann.session)).json], [401, { error: "google_sign_in_required" }]);
  assert.equal((await s.call("DELETE", "/v1/account", { session: ann.session })).status, 401);
  assert.deepEqual((await del({ code: "used-or-made-up" }, ann.session)).json, { error: "google_refused" });
  // Bob's Google account can't delete Ann's account from Ann's device.
  s.google.person("bob-fresh", "sub-2", "bob@example.com");
  assert.deepEqual((await del({ code: "bob-fresh" }, ann.session)).json, { error: "other_account" });
  // A Google account Banana has never seen has nothing to delete.
  s.google.person("new", "sub-9", "new@example.com");
  assert.deepEqual((await del({ code: "new" })).json, { error: "no_account" });
  assert.equal(await s.count("accounts"), 2);

  // Without any session (the website, or a device whose session ended), the fresh sign-in is enough.
  s.google.person("ann-fresh", "sub-1", "ann@example.com");
  assert.equal((await del({ code: "ann-fresh" })).status, 204);
  assert.equal(await s.count("accounts"), 1);
});

test("disconnecting keeps who the Google account is, so it signs in to the same account and can delete it", async () => {
  const s = setup();
  s.google.person("c1", "sub-1", "ann@example.com");
  const ann = (await s.signIn("c1", device("phone-0001"))).json;
  assert.equal((await s.call("DELETE", "/v1/google", { body: { email: "ann@example.com" }, session: ann.session })).status, 204);
  const link = await s.db.first("SELECT status, refresh_token FROM google_links");
  assert.deepEqual([link.status, link.refresh_token], ["unlinked", null]);
  // Still signed in, with no Google account listed and none to watch.
  const me = await s.call("GET", "/v1/account", { session: ann.session });
  assert.deepEqual([me.status, me.json.google], [200, []]);
  assert.equal((await s.call("PUT", "/v1/google/calendars", { body: { email: "ann@example.com", ids: ["primary"] }, session: ann.session })).status, 404);
  // Signing in again from another device finds the same account.
  s.google.person("c2", "sub-1", "ann@example.com", "refresh-sub-1-new");
  const again = (await s.signIn("c2", device("mac-00000001", { platform: "mac" }))).json;
  assert.equal(again.account.id, ann.account.id);
  assert.deepEqual(again.account.google.map((g) => g.status), ["ok"]);
});

test("access: an identity link has none, a code sign-in gives it, a code without a refresh token leaves things as they were", async () => {
  const s = setup();
  s.google.identity("t-ann", "sub-1", "ann@example.com");
  const first = await s.call("POST", "/v1/google/identity", { body: { idToken: "t-ann", device: device("phone-0001") } });
  const { session } = first.json;
  assert.deepEqual(first.json.account.google.map((g) => [g.status, g.access]), [["ok", false]]);

  // Signing in again with a code: the service now holds a token, the link is 'ok' with access.
  s.google.person("c1", "sub-1", "ann@example.com");
  const again = await s.signIn("c1", device("phone-0001"), session);
  assert.deepEqual(again.json.account.google.map((g) => [g.status, g.access]), [["ok", true]]);
  assert.ok((await s.db.first("SELECT refresh_token FROM google_links")).refresh_token);

  // Google leaves the refresh token out of a later exchange (already granted): the held one stays.
  s.google.person("c2", "sub-1", "ann@example.com", null);
  const kept = await s.signIn("c2", device("phone-0001"), session);
  assert.deepEqual(kept.json.account.google.map((g) => [g.status, g.access]), [["ok", true]]);

  // A second Google account, by identity: no access; a code without a token for it: still 'ok', no access, not 'refused'.
  s.google.identity("t-work", "sub-2", "ann@work.example");
  await s.call("POST", "/v1/google/identity", { body: { idToken: "t-work", device: device("phone-0001") }, session });
  s.google.person("c3", "sub-2", "ann@work.example", null);
  const work = await s.signIn("c3", device("phone-0001"), session);
  assert.deepEqual(work.json.account.google.map((g) => [g.email, g.status, g.access]),
    [["ann@example.com", "ok", true], ["ann@work.example", "ok", false]]);
  // Identity sign-ins never take access away.
  const back = await s.call("POST", "/v1/google/identity", { body: { idToken: "t-ann", device: device("phone-0001") }, session });
  assert.equal(back.json.account.google[0].access, true);
});

test("an account holds a handful of device rows, not thousands (audit run-1)", async () => {
  const s = setup();
  s.google.person("c1", "sub-1", "ann@example.com");
  const { session } = (await s.signIn("c1", device("phone-0001"))).json;
  let last;
  for (let n = 2; n <= 26; n++) {
    last = await s.call("PUT", `/v1/devices/dev-${String(n).padStart(5, "0")}`, { session,
      body: { platform: "ipad", push: n.toString(16).padStart(64, "0"), pushEnv: "production", bundle: "app.banana.Banana" } });
  }
  assert.equal(last.status, 409);
  assert.equal(last.json.error, "too_many_devices");
  assert.equal(await s.count("devices"), 25);
  // One of its own again is fine.
  assert.equal((await s.call("PUT", "/v1/devices/dev-00002", { session, body: { platform: "ipad", pushEnv: "production", bundle: "app.banana.Banana" } })).status, 204);
});

// A Google account's authority over a Banana account ends when it is disconnected, unless it is
// the account's only identity (which must stay able to come back and delete).
async function twoIdentities() {
  const s = setup();
  s.google.person("c1", "sub-1", "ann@example.com");
  s.google.person("c2", "sub-2", "ann@work.example");
  const ann = (await s.signIn("c1", device("phone-0001"))).json;
  await s.signIn("c2", device("phone-0001"), ann.session);
  return { s, ann };
}

test("a disconnected Google account cannot sign in or delete while another identity remains", async () => {
  const { s, ann } = await twoIdentities();
  assert.equal((await s.call("DELETE", "/v1/google", { body: { email: "ann@work.example" }, session: ann.session })).status, 204);
  s.google.person("c3", "sub-2", "ann@work.example", "refresh-sub-2-new");
  const again = await s.signIn("c3", device("laptop-0001"));
  assert.deepEqual([again.status, again.json.error], [403, "disconnected"]);
  s.google.identity("t-work", "sub-2", "ann@work.example");
  assert.equal((await s.call("POST", "/v1/google/identity", { body: { idToken: "t-work", device: device("laptop-0001") } })).status, 403);
  assert.equal(await s.count("sessions"), 1);
  assert.equal(await s.count("devices"), 1);
  s.google.person("c4", "sub-2", "ann@work.example", "refresh-sub-2-del");
  const gone = await s.call("DELETE", "/v1/account", { body: { code: "c4" } });
  assert.deepEqual([gone.status, gone.json.error], [403, "disconnected"]);
  assert.equal(await s.count("accounts"), 1);
  // A signed-in device adds it back.
  s.google.person("c5", "sub-2", "ann@work.example", "refresh-sub-2-back");
  assert.equal((await s.signIn("c5", device("phone-0001"), ann.session)).status, 200);
  assert.equal((await s.db.first("SELECT status FROM google_links WHERE sub = 'sub-2'")).status, "ok");
});

test("disconnecting a Google account ends the sessions it proved; sessions another identity proved stay", async () => {
  const { s, ann } = await twoIdentities();
  s.google.person("c3", "sub-2", "ann@work.example");
  const work = (await s.signIn("c3", device("laptop-0001"))).json;
  assert.equal((await s.call("GET", "/v1/account", { session: work.session })).status, 200);
  assert.equal((await s.call("DELETE", "/v1/google", { body: { email: "ann@work.example" }, session: ann.session })).status, 204);
  assert.equal((await s.call("GET", "/v1/account", { session: work.session })).status, 401);
  assert.equal((await s.call("GET", "/v1/account", { session: ann.session })).status, 200);
});

test("a session with no recorded identity ends when one of several identities is disconnected", async () => {
  const { s, ann } = await twoIdentities();
  await s.db.run("UPDATE sessions SET google_sub = NULL");
  assert.equal((await s.call("DELETE", "/v1/google", { body: { email: "ann@work.example" }, session: ann.session })).status, 204);
  assert.equal((await s.call("GET", "/v1/account", { session: ann.session })).status, 401);
});

test("Google refusing one identity ends the sessions it proved, not the others", async () => {
  const { s, ann } = await twoIdentities();
  s.google.person("c3", "sub-2", "ann@work.example");
  const work = (await s.signIn("c3", device("laptop-0001"))).json;
  s.google.refused.add("refresh-sub-2");
  s.advance(2 * DAY);
  await runJob(s.deps);
  assert.equal((await s.db.first("SELECT status FROM google_links WHERE sub = 'sub-2'")).status, "refused");
  assert.equal((await s.call("GET", "/v1/account", { session: work.session })).status, 401);
  assert.equal((await s.call("GET", "/v1/account", { session: ann.session })).status, 200);
});

test("Mail is connected exactly when the Google account is, with gmail.modify", async () => {
  const s = setup();
  const scopes = "openid email https://www.googleapis.com/auth/calendar https://www.googleapis.com/auth/gmail.modify";
  s.google.person("c1", "sub-1", "ann@example.com", "refresh-sub-1", { scopes });
  const ann = (await s.signIn("c1", device("phone-0001"))).json;
  await s.db.run("INSERT INTO feature_access VALUES (?,?,1,NULL,?)", ann.account.id, "email", s.now());
  const on = (await s.call("GET", "/v1/account", { session: ann.session })).json.google[0].capabilities;
  assert.deepEqual([on.calendarRead, on.mailRead, on.mailModify, on.mailSend], [true, true, true, true]);
  assert.equal((await s.call("DELETE", "/v1/google", { body: { email: "ann@example.com" }, session: ann.session })).status, 204);
  s.google.person("c2", "sub-1", "ann@example.com", "refresh-sub-1-new", { scopes });
  const back = (await s.signIn("c2", device("phone-0001"))).json;
  assert.equal(back.account.google[0].capabilities.mailModify, true, "connected again: Mail with it");
  s.google.person("c3", "sub-1", "ann@example.com", "refresh-sub-1-3", { scopes: "openid email https://www.googleapis.com/auth/calendar https://www.googleapis.com/auth/gmail.readonly" });
  const read = (await s.signIn("c3", device("phone-0001"), back.session ?? ann.session)).json;
  assert.deepEqual([read.account.google[0].capabilities.mailRead, read.account.google[0].capabilities.mailModify], [false, false], "no read-only Mail");
});

test("an ended session tells the app to prove itself again; a deleted account just says signed out", async () => {
  const { s, ann } = await twoIdentities();
  await s.db.run("UPDATE sessions SET google_sub = 'sub-2'");
  assert.equal((await s.call("DELETE", "/v1/google", { body: { email: "ann@work.example" }, session: ann.session })).status, 204);
  const ended = await s.call("GET", "/v1/account", { session: ann.session });
  assert.deepEqual([ended.status, ended.json], [401, { error: "signed_out", reprove: true }]);
  // The app proves itself again with the Google account still linked: a new session, same account.
  s.google.identity("t-ann", "sub-1", "ann@example.com");
  const again = await s.call("POST", "/v1/google/identity", { body: { idToken: "t-ann", device: device("phone-0001") } });
  assert.equal(again.status, 200);
  assert.equal(again.json.account.id, ann.account.id);
  assert.equal((await s.call("GET", "/v1/account", { session: again.json.session })).status, 200);
  // Deleting the account: no proving again, the account is gone.
  s.google.person("del", "sub-1", "ann@example.com", "refresh-del");
  assert.equal((await s.call("DELETE", "/v1/account", { body: { code: "del" } })).status, 204);
  const gone = await s.call("GET", "/v1/account", { session: again.json.session });
  assert.deepEqual([gone.status, gone.json], [401, { error: "signed_out", deleted: true }], "told it was deleted: no signing back in by itself");
  // A month on, only a plain signed out; an unknown token never says more.
  s.advance(31 * DAY);
  await runJob(s.deps);
  assert.deepEqual((await s.call("GET", "/v1/account", { session: again.json.session })).json, { error: "signed_out" });
  assert.deepEqual((await s.call("GET", "/v1/account", { session: "x".repeat(43) })).json, { error: "signed_out" });
});

test("a session proven by a Google account the service holds no token for needs a fresh proof every 30 days", async () => {
  const s = setup();
  s.google.identity("t-ann", "sub-1", "ann@example.com");
  const ann = (await s.call("POST", "/v1/google/identity", { body: { idToken: "t-ann", device: device("phone-0001") } })).json;
  s.advance(29 * DAY);
  assert.equal((await s.call("GET", "/v1/account", { session: ann.session })).status, 200);
  // Proven again with the same Google account while signed in: 30 more days.
  assert.equal((await s.call("POST", "/v1/google/identity", { body: { idToken: "t-ann", device: device("phone-0001") }, session: ann.session })).status, 200);
  s.advance(29 * DAY);
  assert.equal((await s.call("GET", "/v1/account", { session: ann.session })).status, 200);
  s.advance(2 * DAY);
  const late = await s.call("GET", "/v1/account", { session: ann.session });
  assert.deepEqual([late.status, late.json.reprove], [401, true]);
  // Ended or expired sessions are kept a month for that answer, then go.
  s.advance(31 * DAY);
  await runJob(s.deps);
  assert.equal(await s.count("sessions"), 0);
});

test("a session proven by a Google account the service holds a token for is checked by the daily job, not by age", async () => {
  const s = setup();
  s.google.person("c1", "sub-1", "ann@example.com");
  const ann = (await s.signIn("c1", device("phone-0001"))).json;
  s.advance(90 * DAY);
  assert.equal((await s.call("GET", "/v1/account", { session: ann.session })).status, 200);
});

test("a device row moves to another account only with its install's secret", async () => {
  const s = setup();
  const SECRET = "s".repeat(43), OTHER = "o".repeat(43);
  s.google.person("ann", "sub-ann", "ann@example.com");
  s.google.person("bob", "sub-bob", "bob@example.com");
  s.google.person("bob2", "sub-bob", "bob@example.com", "refresh-bob-2");
  s.google.person("bob3", "sub-bob", "bob@example.com", "refresh-bob-3");
  const ann = (await s.signIn("ann", device("phone-0001", { secret: SECRET }))).json;
  // Someone who knows only the id (or a wrong secret) can't take the row.
  for (const [code, dev] of [["bob", device("phone-0001")], ["bob2", device("phone-0001", { secret: OTHER })]]) {
    const taken = await s.signIn(code, dev);
    assert.deepEqual([taken.status, taken.json.error], [409, "device_taken"]);
  }
  assert.equal((await s.db.first("SELECT account_id FROM devices WHERE id = 'phone-0001'")).account_id, ann.account.id);
  assert.equal(await s.count("sessions"), 1, "no session for the refused sign-in");
  // The install itself, signed in as someone else, keeps its row.
  const bob = await s.signIn("bob3", device("phone-0001", { secret: SECRET }));
  assert.equal(bob.status, 200);
  assert.equal((await s.db.first("SELECT account_id FROM devices WHERE id = 'phone-0001'")).account_id, bob.json.account.id);
  // Only the hash is kept.
  assert.equal(JSON.stringify(await s.db.all("SELECT * FROM devices")).includes(SECRET), false);
});

test("a device row from before secrets moves as before, and its owner's next registration gives it one", async () => {
  const s = setup();
  s.google.person("ann", "sub-ann", "ann@example.com");
  s.google.person("bob", "sub-bob", "bob@example.com");
  const ann = (await s.signIn("ann", device("phone-0001"))).json;
  assert.equal((await s.db.first("SELECT secret_hash FROM devices")).secret_hash, null);
  assert.equal((await s.call("PUT", "/v1/devices/phone-0001", { body: device("phone-0001", { secret: "s".repeat(43) }), session: ann.session })).status, 204);
  assert.notEqual((await s.db.first("SELECT secret_hash FROM devices")).secret_hash, null);
  assert.equal((await s.signIn("bob", device("phone-0001"))).status, 409);
  // A bad secret is a bad device.
  assert.equal((await s.call("PUT", "/v1/devices/phone-0001", { body: device("phone-0001", { secret: "short" }), session: ann.session })).status, 400);
});

test("a JSON body without Content-Length is read only up to its limit", async () => {
  const s = setup();
  let pulled = 0;
  const chunk = new TextEncoder().encode("x".repeat(64 * 1024));
  const body = new ReadableStream({ pull(controller) { pulled++; if (pulled > 200) controller.close(); else controller.enqueue(chunk); } });
  const r = await s.app.request("/v1/diagnostics", { method: "POST", body, duplex: "half", headers: { "content-type": "application/json" } });
  assert.equal(r.status, 413);
  assert.ok(pulled < 10, `read ${pulled} chunks of 64 KiB for a 256 KiB limit`);
});

test("deleting the account ends its sessions before its data goes, and a write arriving after is refused", async () => {
  const s = setup();
  s.google.person("c1", "sub-1", "ann@example.com");
  const ann = (await s.signIn("c1", device("phone-0001"))).json;
  const change = (id) => ({ device: "phone-0001", changes: [{ type: "core.smartSettings", id, set: { v: { a: 1 } }, clocks: { v: `${s.now()}.0000.phone-0001` } }] });
  assert.equal((await s.call("POST", "/v2/sync", { session: ann.session, body: change("smart-settings") })).status, 200);
  // A write that passed its session check just before the delete reaches a space being wiped.
  const stub = s.deps.spaces.get(`sp_${ann.account.id}`);
  s.google.person("del", "sub-1", "ann@example.com", "refresh-del");
  assert.equal((await s.call("DELETE", "/v1/account", { body: { code: "del" } })).status, 204);
  await assert.rejects(stub.sync({ account: ann.account.id, device: "phone-0001", platform: "iphone", since: 0, changes: [], now: s.now() }), (e) => e.name === "SpaceClosed");
  await s.settle();
  assert.deepEqual(await stub.recordBlob("a".repeat(64), 1, s.now(), "podcast.listen"), { ok: false, reason: "closed" });
  assert.equal((await s.call("POST", "/v2/sync", { session: ann.session, body: change("x") })).status, 401);
});

test("with push topics configured, a device must name one of them as its bundle", async () => {
  const s = setup({ config: { apnsTopics: ["app.banana.Banana"] } });
  s.google.person("c1", "sub-1", "ann@example.com");
  assert.equal((await s.signIn("c1", device("phone-0001", { bundle: "com.someone.else" }))).status, 400);
  const ann = (await s.signIn("c1", device("phone-0001"))).json;
  assert.equal((await s.call("PUT", "/v1/devices/phone-0002", { body: device("phone-0002", { bundle: "com.someone.else" }), session: ann.session })).status, 400);
  assert.equal((await s.call("PUT", "/v1/devices/phone-0002", { body: device("phone-0002"), session: ann.session })).status, 204);
});

test("first signup queues one welcome; linking, signing in again and overlapping workers send no duplicates", async () => {
  const { deliverSignupWelcomes } = await import("../src/signup-welcome.js");
  const s = setup();
  const messages = [];
  s.deps.config.welcomeReplyTo = "owner@plan.example";
  s.deps.config.welcomeFounderName = "Noor";
  const { cloudflareEmail } = await import("../src/booking/email.js");
  s.deps.email = cloudflareEmail({ async send(message) { messages.push(message); return { messageId: "welcome" }; } });
  s.google.person("first", "sub-first", "first@plan.example");
  s.google.person("second", "sub-second", "second@plan.example");
  const first = await s.signIn("first", device("phone-0001"));
  await s.signIn("second", device("phone-0001"), first.json.session);
  await s.signIn("first", device("phone-0002"));
  await Promise.all([deliverSignupWelcomes(s.deps), deliverSignupWelcomes(s.deps)]);
  assert.equal(messages.length, 1);
  assert.equal(messages[0].to, "first@plan.example");
  assert.equal(messages[0].replyTo, "owner@plan.example");
  assert.equal(messages[0].text.split("\n")[0], "Thanks for trying Banana. I’m Noor, the founder.");
  assert.ok(messages[0].text.includes("Your reply comes straight to me"));
  assert.equal(Object.hasOwn(messages[0], "html"), false);
  assert.equal(await s.count("signup_welcomes"), 0);
});

test("signing in rotates the proven installation and preserves another device's session",async()=>{
  const s=setup();
  s.google.person("same","same-sub","person@plan.example","refresh");
  const a=device("phone-owned",{secret:"a".repeat(40)}), b=device("ipad-owned",{secret:"b".repeat(40)});
  const first=(await s.signIn("same",a)).json, tablet=(await s.signIn("same",b)).json;
  const fresh=(await s.signIn("same",a)).json;
  assert.notEqual(first.session,fresh.session);
  assert.equal((await s.signIn("same",{...a,secret:"c".repeat(40)})).status,409);
  for (const current of [fresh,tablet]) assert.equal((await s.call("GET","/v1/account",{session:current.session})).status,200);
  assert.equal((await s.call("GET","/v1/account",{session:first.session})).status,401);
  assert.equal(await s.count("sessions","install_id=? AND ended_at IS NULL",a.id),1);
});
