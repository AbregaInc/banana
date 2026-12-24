import test from "node:test";
import assert from "node:assert/strict";
import { setup, device, DAY, TOKEN_KEY } from "./helpers.js";
import { createVault } from "../src/crypto.js";
import { ADMIT_SQL, providerOperation, forgetOldOperations, MOST_UNSENT, MOST_HELD, RECENT_UNSENT, operationFailure } from "../src/provider-operation.js";

async function world() {
  const s = setup();
  s.google.person("c", "sub-ann", "ann@example.com");
  const ann = (await s.signIn("c", device("phone-0001"))).json;
  const vault = createVault(TOKEN_KEY, s.deps.random);
  const refused = (id) => providerOperation(s.deps, vault, {
    account: ann.account.id, operationID: id, googleSub: "sub-ann", provider: "test", resource: { id }, request: { body: "x".repeat(1000) },
    enabled: async () => true, prepare: async () => operationFailure(409, "not now"), dispatch: async () => ({ status: 200, body: {} }), reconcile: async () => null,
  });
  const sendable = (id) => providerOperation(s.deps, vault, {
    account: ann.account.id, operationID: id, googleSub: "sub-ann", provider: "test", resource: { id }, request: { body: "x".repeat(1000) },
    enabled: async () => true, prepare: async () => null, dispatch: async () => ({ status: 200, body: {} }), reconcile: async () => null,
  });
  const enqueue = (provider, id, reachable = false) => providerOperation(s.deps, vault, {
    account: ann.account.id, operationID: id, googleSub: "sub-ann", provider, resource: { id }, request: { id },
    enabled: async () => true, prepare: async () => reachable ? null : operationFailure(502, "temporarily unavailable"),
    dispatch: async () => ({ status: 200, body: { id } }), reconcile: async () => null,
  });
  return { s, refused, sendable, enqueue };
}

test("a burst of MOST_UNSENT operations that never reached their provider is refused; old ones go", async () => {
  const { s, refused } = await world();
  for (let i = 0; i < MOST_UNSENT; i++) assert.equal((await refused(`op-${i}`)).status, 409);
  assert.equal((await refused("op-one-more")).status, 429);
  assert.equal(await s.count("provider_operations"), MOST_UNSENT);
  assert.equal((await refused("op-0")).status, 409);
  s.advance(8 * DAY);
  await forgetOldOperations(s.deps);
  assert.equal(await s.count("provider_operations"), 0);
  assert.equal((await refused("op-later")).status, 409);
});

test("unsent operations older than the burst window never block new ones, and are still sent when retried", async () => {
  const { s, refused, sendable } = await world();
  for (let i = 0; i < MOST_UNSENT; i++) assert.equal((await refused(`op-${i}`)).status, 409);
  assert.equal((await refused("blocked-now")).status, 429);
  s.advance(RECENT_UNSENT + 1000);
  assert.equal(await s.count("provider_operations"), MOST_UNSENT);
  assert.equal((await refused("fresh-1")).status, 409);
  assert.equal((await refused("fresh-2")).status, 409);
  assert.equal((await sendable("op-0")).status, 200);
  assert.equal((await sendable("op-99")).status, 200);
});

test("an account never holds more than MOST_HELD unsent operations, however old", async () => {
  const { s, refused } = await world();
  for (let i = 0; i < MOST_HELD; i++) {
    if (i % MOST_UNSENT === 0) s.advance(RECENT_UNSENT + 1000);
    assert.equal((await refused(`op-${i}`)).status, 409);
  }
  s.advance(RECENT_UNSENT + 1000);
  assert.equal((await refused("one-too-many")).status, 429);
  assert.equal(await s.count("provider_operations"), MOST_HELD);
});

test("a provider backlog preserves room within both hard limits for unrelated queues and their retries", async () => {
  for (const [busy, other, third] of [["mail","calendar","mail-draft"],["calendar","mail-draft","mail"],["mail-draft","mail","calendar"]]) {
    const { s, enqueue } = await world();
    for (let i = 0; i < MOST_UNSENT - 2; i++) assert.equal((await enqueue(busy, "busy-" + i)).status, 502);
    const full = await enqueue(busy, "new");
    assert.equal(full.status, 429);
    assert.equal(full.body.error.scope, "operation_queue");
    assert.equal((await enqueue(other, "other")).status, 502);
    assert.equal((await enqueue(other, "other-again")).status, 429);
    assert.equal((await enqueue(third, "third")).status, 502);
    assert.equal(await s.count("provider_operations"), MOST_UNSENT);
    assert.equal((await enqueue(busy, "busy-0", true)).status, 200);
    assert.equal((await enqueue(busy, "new")).status, 502);
    assert.equal((await enqueue(busy, "busy-0", true)).status, 200);
    assert.equal((await enqueue(busy, "another")).status, 429);
    assert.equal((await enqueue(other, "other", true)).status, 200);
    assert.equal((await enqueue(third, "third", true)).status, 200);
    assert.equal((await enqueue(busy, "another")).status, 429);
    assert.equal((await enqueue(other, "other-again", true)).status, 200);
    s.advance(RECENT_UNSENT + 1);
    assert.equal((await enqueue(busy, "another")).status, 502);
  }
});

test("concurrent requests cannot all claim the same last opening", async () => {
  const { s, enqueue } = await world();
  const results = await Promise.all(Array.from({length: MOST_UNSENT + 20}, (_, n) => enqueue("mail", "race-" + n)));
  assert.equal(results.filter(r => r.status === 502).length, MOST_UNSENT - 2);
  assert.equal(await s.count("provider_operations"), MOST_UNSENT - 2);
  assert.equal((await enqueue("calendar", "event", true)).status, 200);
  assert.equal((await enqueue("mail-draft", "draft", true)).status, 200);
});

test("admission reads the pending account range and keeps capacity for old and new queue classes", async () => {
  const { s, enqueue, refused } = await world();
  const plan = (await s.deps.db.all("EXPLAIN QUERY PLAN " + ADMIT_SQL, ...Array(17).fill(0))).map(r => r.detail).join("\n");
  assert.match(plan, /SEARCH provider_operations USING (?:COVERING )?INDEX provider_operations_admission \(account_id=\?\)/);
  assert.doesNotMatch(plan, /SCAN provider_operations|TEMP B-TREE/);
  for (let i = 0; i < MOST_HELD - 2; i++) {
    if (i % (MOST_UNSENT - 2) === 0) s.advance(RECENT_UNSENT + 10);
    if (i === 0) assert.equal((await refused("legacy")).status, 409);
    else assert.equal((await enqueue("mail", "held-" + i)).status, 502);
  }
  s.advance(RECENT_UNSENT + 10);
  assert.equal((await enqueue("mail", "blocked")).status, 429);
  assert.equal((await enqueue("calendar", "event")).status, 502);
  assert.equal((await enqueue("mail-draft", "draft")).status, 502);
  assert.equal(await s.count("provider_operations"), MOST_HELD);
  assert.equal((await enqueue("calendar", "next")).status, 429);
});

test("only a strictly newer success on the same account and resource can retire an unsent edit", async () => {
  for (const change of ["account", "resource", "same time", "failure", "newer success", "draft"]) {
    const s = setup(), vault = createVault(TOKEN_KEY, s.deps.random);
    const sign = async key => {
      s.google.person(key, "sub-" + key, key + "@plan.example");
      return (await s.signIn(key, device("device-" + key))).json.account.id;
    };
    const account = await sign("first"), other = await sign("second");
    let writes = 0;
    const act = (id, ready) => providerOperation(s.deps, vault, {
      account: id === "b" && change === "account" ? other : account,
      operationID: id, googleSub: "sub-first", provider: change === "draft" ? "mail-draft" : "mail",
      resource: change === "resource" ? id : "same", request: { id },
      enabled: async () => true, prepare: async () => ready ? null : operationFailure(502, "offline"),
      dispatch: async () => {
        writes++;
        return id === "b" && change === "failure" ? operationFailure(404, "missing") : { status: 200, body: {} };
      },
    });
    assert.equal((await act("a", false)).status, 502);
    if (change !== "same time") s.advance(1);
    assert.equal((await act("b", true)).status, change === "failure" ? 404 : 200);
    for (let i = 0; i < 2; i++) assert.equal((await act("a", true)).status, change === "newer success" ? 412 : 200, change);
    assert.equal(writes, change === "newer success" ? 1 : 2, change);
  }
});

test("both conflict and dispatch fence the exact item using indexed lookups", async () => {
  const { CLAIM_SQL, STALE_SQL } = await import("../src/provider-operation.js");
  const s = setup();
  for (const sql of [CLAIM_SQL, STALE_SQL]) {
    const args = Array(sql.split("?").length - 1).fill(1);
    const plan = (await s.db.all("EXPLAIN QUERY PLAN " + sql, ...args)).map(r => r.detail).join("\n");
    assert.match(plan, /SEARCH provider_operations USING INDEX .*\(account_id=\? AND operation_id=\?\)/);
    assert.match(plan, /SEARCH newer USING INDEX provider_operations_item .*created_at>\?/);
    if (sql === CLAIM_SQL) assert.match(plan, /SEARCH other USING INDEX provider_operations_writer/);
    assert.doesNotMatch(plan, /SCAN|TEMP B-TREE/);
  }
});
