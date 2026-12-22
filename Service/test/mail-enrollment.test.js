import { test } from "node:test";
import assert from "node:assert/strict";
import { setup, device } from "./helpers.js";
import { configFrom } from "../src/config.js";
import { ENROLL_EMAIL } from "../src/mail-enrollment.js";
import { featureAllowed } from "../src/feature-access.js";

const gmail = "https://www.googleapis.com/auth/gmail.modify";
const calendar = "https://www.googleapis.com/auth/calendar.events";
const scopes = [calendar, gmail].join(" ");

function service(mode = "open") {
  const { mailEnrollment } = configFrom({ MAIL_ENROLLMENT: mode });
  const s = setup({ config: { mailEnrollment } });
  s.google.person("full", "sub-owner", "noor@plan.example", "refresh", { scopes });
  s.google.person("limited", "sub-owner", "noor@plan.example", "refresh", { scopes: calendar });
  return s;
}

function connect(s, code = "full", enrollEmail = true, session, dev = device("device-current")) {
  return s.call("POST", "/v1/google", { body: { code, device: dev, enrollEmail }, session });
}

test("Mail enrollment is closed by default and requires both the request and verified Gmail consent", async () => {
  assert.equal(configFrom({}).mailEnrollment, false);
  for (const [mode, code, request] of [["", "full", true], ["yes", "full", true], ["open", "full", false],
    ["open", "full", "true"], ["open", "limited", true]]) {
    const s = service(mode);
    const { json } = await connect(s, code, request);
    assert.deepEqual(json.account.featureAccess.enabled, []);
    assert.equal(json.account.google[0].capabilities.calendarWrite, true);
  }
  const s = service();
  assert.deepEqual((await s.signIn("full", device("device-normal"))).json.account.featureAccess.enabled, []);
  s.google.person("no-token", "sub-new", "another@plan.example", null, { scopes });
  assert.deepEqual((await connect(s, "no-token", true, undefined, device("device-new"))).json.account.featureAccess.enabled, []);
});

test("New users and Calendar upgrades can opt in to Mail without any other feature or duplicate grants", async () => {
  for (const prior of [false, true]) {
    const s = service();
    const existing = prior ? (await connect(s, "limited", false)).json : null;
    const { json } = await connect(s, "full", true, existing?.session);
    const session = existing?.session ?? json.session;
    assert.deepEqual(json.account.featureAccess.enabled, ["email"]);
    assert.deepEqual(json.account.featureAccess.persistent, ["email"]);
    assert.equal(await featureAllowed(s.deps, json.account.id, "email"), true);
    if (existing) assert.equal(existing.account.id, json.account.id);
    const first = await s.db.all("SELECT * FROM feature_access");
    s.advance(2000);
    await connect(s, "full", true, session);
    assert.deepEqual(await s.db.all("SELECT * FROM feature_access"), first);
    assert.equal(first.length, 1);
    s.deps.config.mailEnrollment = false;
    assert.equal(await featureAllowed(s.deps, json.account.id, "email"), true);
  }
});

test("Enrollment never replaces a denial or extends a timed or expired grant", async () => {
  for (const [enabled, offset] of [[0, null], [1, -1], [1, 60000]]) {
    const s = service();
    const { json } = await connect(s, "limited", false);
    const deadline = offset === null ? null : s.now() + offset;
    await s.db.run("INSERT INTO feature_access VALUES (?, 'email', ?, ?, ?)", json.account.id, enabled, deadline, s.now());
    const before = await s.db.all("SELECT * FROM feature_access");
    const next = await connect(s, "full", true, json.session);
    assert.deepEqual(await s.db.all("SELECT * FROM feature_access"), before);
    assert.deepEqual(next.json.account.featureAccess.enabled, offset > 0 ? ["email"] : []);
  }
});

test("An older device blocks enrollment and identity-only sign-in cannot opt in", async () => {
  const s = service();
  const first = (await connect(s, "full", true, undefined, device("device-old", {providerProtocol: 0}))).json;
  await connect(s, "full", true, first.session);
  assert.deepEqual(await s.db.all("SELECT * FROM feature_access"), []);
  s.google.identity("identity", "sub-owner", "noor@plan.example");
  const identity = await s.call("POST", "/v1/google/identity", {
    body: { idToken: "identity", device: device("device-old"), enrollEmail: true }, session: first.session,
  });
  assert.deepEqual(identity.json.account.featureAccess.enabled, []);
  assert.deepEqual((await connect(s, "full", true, first.session)).json.account.featureAccess.enabled, ["email"]);
});

test("Enrollment uses indexed Google and device lookups within the sign-in transaction", async () => {
  const s = service();
  const query = (await s.db.all("EXPLAIN QUERY PLAN " + ENROLL_EMAIL, s.now(), "sub", "account")).map(row => row.detail).join("\n");
  assert.match(query, /SEARCH g USING INDEX/);
  assert.match(query, /SEARCH d USING INDEX devices_account/);
  assert.doesNotMatch(query, /SCAN (g|d|devices|google_links|feature_access)\b/);
});

test("Reconnect needs a usable linked grant and a new scope confirmation even when the old token is retained", async () => {
  const s = service();
  const first = (await connect(s, "full", false)).json;
  s.google.person("retained", "sub-owner", "noor@plan.example", null, { scopes });
  s.google.person("missing", "sub-owner", "noor@plan.example", null, { scopes: "" });
  assert.deepEqual((await connect(s, "missing", true, first.session)).json.account.featureAccess.enabled, []);
  assert.deepEqual((await connect(s, "retained", true, first.session)).json.account.featureAccess.enabled, ["email"]);
});

test("A link belonging to a different Banana account cannot enroll either account", async () => {
  const s = service();
  await connect(s, "full", false);
  s.google.person("second", "sub-second", "other@plan.example");
  const second = (await connect(s, "second", false, undefined, device("device-other"))).json;
  const response = await connect(s, "full", true, second.session, device("device-other"));
  assert.equal(response.status, 409);
  assert.deepEqual(await s.db.all("SELECT * FROM feature_access"), []);
});
