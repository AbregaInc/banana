import test from "node:test";
import assert from "node:assert/strict";
import { setup, device, DAY, TOKEN_KEY as TOKEN } from "./helpers.js";
import { createVault } from "../src/crypto.js";
import { providerOperation, operationFailure } from "../src/provider-operation.js";
import { sweepStaleOperations, settleOperation, SWEEP_AFTER, SWEEP_BATCH, SWEEP_PER_ACCOUNT, NEVER_REPLAY_UNSENT, interleave, DEFER_SQL, ACCOUNTS_SQL, CANDIDATES_SQL, EARLIER_SQL, SUPERSEDED_SQL } from "../src/operation-sweep.js";

async function world() {
  const s = setup();
  s.google.person("c", "sub-ann", "ann@example.com");
  const ann = (await s.signIn("c", device("phone-0001"))).json;
  s.google.person("c2", "sub-bob", "bob@example.com");
  const bob = (await s.signIn("c2", device("phone-0002"))).json;
  s.google.person("c3", "sub-cat", "cat@example.com");
  const cat = (await s.signIn("c3", device("phone-0003"))).json;
  const account = ann.account.id;
  const subOf = { [ann.account.id]: "sub-ann", [bob.account.id]: "sub-bob", [cat.account.id]: "sub-cat" };
  const vault = createVault(TOKEN, s.deps.random);
  const run = async (reachable, request, who = account) => providerOperation(s.deps, vault, {
    account: who, operationID: request.operationID, googleSub: subOf[who], provider: "test", resource: { item: request.item }, request,
    enabled: async () => true,
    prepare: async () => (reachable ? null : operationFailure(502, "temporarily unavailable")),
    dispatch: async () => ({ status: 200, body: { sent: request.operationID } }), reconcile: async () => ({ retry: true }),
  });
  const sent = [];
  const handlers = [
    { parse: (x) => x?.kind === "label", run: (_d, _v, acct, req) => { sent.push(req.operationID); return run(true, req, acct); }, maxUnsentAge: null },
    { parse: (x) => x?.kind === "event", run: (_d, _v, acct, req) => { sent.push(req.operationID); return run(true, req, acct); }, maxUnsentAge: NEVER_REPLAY_UNSENT },
  ];
  const stuck = (request, who = account) => run(false, request, who);
  const rows = () => s.deps.db.all("SELECT operation_id,state,response_status FROM provider_operations ORDER BY created_at,operation_id");
  return { s, vault, account, other: bob.account.id, third: cat.account.id, handlers, stuck, run, sent, rows };
}
const op = (n, item, kind = "label") => ({ kind, item, operationID: `00000000-0000-4000-8000-${String(n).padStart(12, "0")}` });

test("an operation nothing finishes is resumed by the service, and a device's retry gets the saved answer", async () => {
  const { s, vault, handlers, stuck, run, sent, rows } = await world();
  await stuck(op(1, "m1"));
  s.advance(SWEEP_AFTER + 1000);
  const out = await sweepStaleOperations(s.deps, vault, handlers);
  assert.deepEqual(out, { replayed: 1, settled: 0, skipped: 0, failed: 0 });
  assert.deepEqual((await rows()).map((r) => [r.state, r.response_status]), [["done", 200]]);
  assert.equal((await run(true, op(1, "m1"))).status, 200);
  assert.deepEqual(sent, [op(1, "m1").operationID]);
});

test("a device is given time first: a fresh operation is left alone", async () => {
  const { s, vault, handlers, stuck, sent } = await world();
  await stuck(op(1, "m1"));
  s.advance(SWEEP_AFTER - 1000);
  assert.deepEqual(await sweepStaleOperations(s.deps, vault, handlers), { replayed: 0, settled: 0, skipped: 0, failed: 0 });
  assert.deepEqual(sent, []);
});

test("changes to one item go oldest first, one per run, so they stay in order", async () => {
  const { s, vault, handlers, stuck, sent } = await world();
  await stuck(op(1, "m1")); s.advance(1000);
  await stuck(op(2, "m1")); s.advance(1000);
  await stuck(op(3, "m2")); s.advance(SWEEP_AFTER + 1000);
  const first = await sweepStaleOperations(s.deps, vault, handlers);
  assert.equal(first.replayed, 2);
  assert.deepEqual(sent, [op(1, "m1").operationID, op(3, "m2").operationID]);
  const second = await sweepStaleOperations(s.deps, vault, handlers);
  assert.equal(second.replayed, 1);
  assert.equal(sent.at(-1), op(2, "m1").operationID);
});

test("an earlier change is not replayed once a later one on the same item has gone out", async () => {
  const { s, vault, handlers, stuck, run, sent, rows } = await world();
  await stuck(op(1, "m1")); s.advance(1000);
  assert.equal((await run(true, op(2, "m1"))).status, 200);
  s.advance(SWEEP_AFTER + 1000);
  assert.deepEqual(await sweepStaleOperations(s.deps, vault, handlers), { replayed: 0, settled: 0, skipped: 0, failed: 0 });
  assert.deepEqual(sent, []);
  assert.equal((await rows()).find((r) => r.operation_id === op(1, "m1").operationID).state, "pending");
});

test("a calendar change that never went out is never applied, at any age: 412 with the receipt a device looks for", async () => {
  const { s, vault, handlers, stuck, run, sent, rows } = await world();
  await stuck(op(1, "e1", "event"));
  s.advance(SWEEP_AFTER + 1000);
  assert.deepEqual(await sweepStaleOperations(s.deps, vault, handlers), { replayed: 0, settled: 1, skipped: 0, failed: 0 });
  assert.deepEqual(sent, []);
  assert.deepEqual((await rows()).map((r) => [r.state, r.response_status]), [["done", 412]]);
  const answer = await run(true, op(1, "e1", "event"));
  assert.equal(answer.status, 412);
  assert.deepEqual(answer.body.bananaOperation, { id: op(1, "e1", "event").operationID, state: "done" });
  await stuck(op(2, "m1")); s.advance(10 * DAY);
  assert.equal((await sweepStaleOperations(s.deps, vault, handlers)).replayed, 1);
});

test("a calendar change that already went out is still resumed, with its stored version", async () => {
  const { s, vault, handlers, stuck, rows, sent } = await world();
  await stuck(op(1, "e1", "event"));
  await s.deps.db.run("UPDATE provider_operations SET state='uncertain', dispatch_cipher=? WHERE operation_id=?", "sealed-context", op(1, "e1", "event").operationID);
  s.advance(SWEEP_AFTER + 1000);
  const out = await sweepStaleOperations(s.deps, vault, handlers);
  assert.equal(out.settled, 0);
  assert.equal(out.replayed + out.failed, 1);
  assert.equal(sent.length, 1);
});

test("a lease that ran out and an outcome never confirmed are resumed too", async () => {
  const { s, vault, handlers, stuck, rows } = await world();
  await stuck(op(1, "m1")); await stuck(op(2, "m2"));
  await s.deps.db.run("UPDATE provider_operations SET state='running',lease='x',lease_until=? WHERE operation_id=?", s.deps.now() + 1000, op(1, "m1").operationID);
  await s.deps.db.run("UPDATE provider_operations SET state='uncertain' WHERE operation_id=?", op(2, "m2").operationID);
  s.advance(SWEEP_AFTER + 2000);
  assert.equal((await sweepStaleOperations(s.deps, vault, handlers)).replayed, 2);
  assert.deepEqual((await rows()).map((r) => r.state), ["done", "done"]);
});

test("what no handler owns (a draft, a send) is never sent by the service", async () => {
  const { s, vault, handlers, stuck, sent, rows } = await world();
  await stuck(op(1, "d1", "draft-send"));
  s.advance(8 * DAY - 1000);
  assert.deepEqual(await sweepStaleOperations(s.deps, vault, handlers), { replayed: 0, settled: 0, skipped: 1, failed: 0 });
  assert.deepEqual(sent, []);
  assert.equal((await rows())[0].state, "pending");
});

test("one account takes at most SWEEP_PER_ACCOUNT operations a run, so the rest wait their turn", async () => {
  const { s, vault, handlers, stuck } = await world();
  for (let i = 0; i < SWEEP_PER_ACCOUNT * 2 + 3; i++) { await stuck(op(i + 1, `m${i}`)); s.advance(10); }
  s.advance(SWEEP_AFTER + 1000);
  assert.equal((await sweepStaleOperations(s.deps, vault, handlers)).replayed, SWEEP_PER_ACCOUNT);
  assert.equal((await sweepStaleOperations(s.deps, vault, handlers)).replayed, SWEEP_PER_ACCOUNT);
  assert.equal((await sweepStaleOperations(s.deps, vault, handlers)).replayed, 3);
});

test("a full turn of persistent failures cannot starve another mail change or a calendar receipt", async () => {
  const { s, vault, handlers, stuck, sent, rows } = await world();
  const requests = [];
  for (let i = 1; i <= SWEEP_PER_ACCOUNT; i++) {
    const request = op(i, "failed-" + i);
    requests.push(request);
    await stuck(request);
    s.advance(1);
  }
  const queued = op(101, "failed-1");
  const healthy = op(102, "other-label");
  const calendar = op(103, "event", "event");
  for (const request of [queued, healthy, calendar]) { await stuck(request); s.advance(1); }
  const normal = handlers[0].run;
  handlers[0].run = (...args) => {
    const index = requests.findIndex(req => req.operationID === args[3].operationID);
    if (index < 0) return normal(...args);
    if (index % 2) throw new Error("unavailable");
    return operationFailure(502, "unavailable");
  };
  const sweep = () => sweepStaleOperations(s.deps, vault, handlers);
  s.advance(SWEEP_AFTER + 1);
  assert.equal((await sweep()).failed, SWEEP_PER_ACCOUNT);
  assert.deepEqual(sent, []);
  s.advance(60_000);
  const next = await sweep();
  assert.equal(next.replayed, 1);
  assert.equal(next.settled, 1);
  assert.deepEqual(sent, [healthy.operationID]);
  const current = await rows();
  assert.equal(current.find(r => r.operation_id === calendar.operationID).response_status, 412);
  assert.equal(current.find(r => r.operation_id === queued.operationID).state, "pending");
  handlers[0].run = normal;
  s.advance(SWEEP_AFTER + 1);
  assert.equal((await sweep()).replayed, SWEEP_PER_ACCOUNT);
  s.advance(SWEEP_AFTER + 1);
  assert.equal((await sweep()).replayed, 1);
  assert.equal(sent.at(-1), queued.operationID);
  assert.equal(new Set(sent).size, SWEEP_PER_ACCOUNT + 2);
});

test("fresh work gets a turn even when the worker resumes after every retry is due", async () => {
  const { s, vault, handlers, stuck, sent } = await world();
  const healthy = op(1001, "unrelated");
  for (let i = 1; i <= SWEEP_PER_ACCOUNT * 2; i++) {
    await stuck(op(i, "unavailable-" + i));
    s.advance(1);
  }
  const normal = handlers[0].run;
  handlers[0].run = (...args) => args[3].operationID === healthy.operationID
    ? normal(...args) : operationFailure(403, "cannot prepare");
  s.advance(SWEEP_AFTER + 1000);
  assert.equal((await sweepStaleOperations(s.deps, vault, handlers)).failed, SWEEP_PER_ACCOUNT);
  s.advance(5000);
  await stuck(healthy);
  s.advance(SWEEP_AFTER);
  assert.equal((await sweepStaleOperations(s.deps, vault, handlers)).failed, SWEEP_PER_ACCOUNT);
  s.advance(DAY);
  assert.equal((await sweepStaleOperations(s.deps, vault, handlers)).replayed, 1);
  assert.deepEqual(sent, [healthy.operationID]);
});

test("overlapping background workers reserve an attempt once while the original device can still retry", async () => {
  const { s, vault, handlers, stuck, run } = await world();
  const request = op(5, "same");
  await stuck(request);
  s.advance(SWEEP_AFTER + 1);
  let attempts = 0;
  handlers[0].run = async () => {
    attempts++;
    return operationFailure(502, "try later");
  };
  await Promise.all([sweepStaleOperations(s.deps, vault, handlers), sweepStaleOperations(s.deps, vault, handlers)]);
  assert.equal(attempts, 1);
  assert.equal((await run(true, request)).status, 200);
  s.advance(SWEEP_AFTER + 1);
  await sweepStaleOperations(s.deps, vault, handlers);
  assert.equal(attempts, 1);
});

test("a big backlog on one account never starves another: accounts take turns", async () => {
  const { s, vault, account, other, handlers, stuck, rows } = await world();
  for (let i = 0; i < 30; i++) { await stuck(op(i + 1, `a${i}`), account); s.advance(10); }
  for (let i = 0; i < 3; i++) { await stuck(op(100 + i, `b${i}`), other); s.advance(10); }
  s.advance(SWEEP_AFTER + 1000);
  const out = await sweepStaleOperations(s.deps, vault, handlers);
  assert.equal(out.replayed, SWEEP_PER_ACCOUNT + 3);
  const mine = (await s.deps.db.all("SELECT state FROM provider_operations WHERE account_id=?", other)).map((r) => r.state);
  assert.deepEqual(mine, ["done", "done", "done"]);
  assert.equal((await rows()).filter((r) => r.state === "pending").length, 20);
});

test("when the whole batch is not enough, every account still gets a share of it", async () => {
  const { s, vault, account, other, third, handlers, stuck } = await world();
  for (const who of [account, other, third]) for (let i = 0; i < SWEEP_PER_ACCOUNT; i++) { await stuck(op(i + 1 + 100 * [account, other, third].indexOf(who), `${who}-${i}`), who); s.advance(10); }
  s.advance(SWEEP_AFTER + 1000);
  const out = await sweepStaleOperations(s.deps, vault, handlers);
  assert.equal(out.replayed, SWEEP_BATCH);
  const done = async (who) => (await s.deps.db.all("SELECT 1 FROM provider_operations WHERE account_id=? AND state='done'", who)).length;
  const shares = [await done(account), await done(other), await done(third)];
  assert.ok(Math.min(...shares) >= 8, `every account takes its turn, got ${shares}`);
  assert.equal(shares.reduce((a, b) => a + b, 0), SWEEP_BATCH);
});

test("interleave: oldest first within an account, accounts in turn", () => {
  const r = (a, n) => ({ account_id: a, n });
  assert.deepEqual(interleave([r("A", 1), r("A", 2), r("A", 3), r("B", 4), r("C", 5), r("B", 6)]).map((x) => x.n), [1, 4, 5, 2, 6, 3]);
  assert.deepEqual(interleave([]), []);
});

test("settleOperation does not touch an operation that is already done", async () => {
  const { s, vault, account, run, rows } = await world();
  assert.equal((await run(true, op(1, "m1"))).status, 200);
  await settleOperation(s.deps, vault, account, op(1, "m1").operationID, 412, "late");
  assert.deepEqual((await rows()).map((r) => [r.state, r.response_status]), [["done", 200]]);
});

test("every sweep query reads an index range, never the table (the first version scanned it per operation and overloaded D1)", async () => {
  const { s } = await world();
  const plan = async (sql, ...args) => (await s.deps.db.all("EXPLAIN QUERY PLAN " + sql, ...args)).map((r) => r.detail).join("\n");
  const candidates = await plan(CANDIDATES_SQL, "a", 1, 1, 1, 1, 100);
  assert.match(await plan(ACCOUNTS_SQL, "", 1, 1, 1, 1, 25), /SEARCH.*provider_operations_sweep_order/);
  const earlier = await plan(EARLIER_SQL, "a", "k", 1, 1, "o");
  const superseded = await plan(SUPERSEDED_SQL, "a", "k", 1);
  assert.match(candidates, /SEARCH.*provider_operations_retry_order/);
  assert.doesNotMatch(candidates, /TEMP B-TREE/);
  const deferral = await plan(DEFER_SQL, 2, "a", "op", "pending", 1, null, null, 1);
  assert.match(deferral, /SEARCH.*\(account_id=\? AND operation_id=\?\)/);
  assert.doesNotMatch(deferral, /SCAN/);
  assert.match(earlier, /provider_operations_item \(account_id=\? AND resource_key=\?/);
  assert.match(superseded, /provider_operations_item \(account_id=\? AND resource_key=\?/);
  for (const text of [candidates, earlier, superseded]) assert.doesNotMatch(text, /SCAN/);
});


test("a settlement requires the lease the worker read and an operation still awaiting dispatch", async () => {
  const {s,vault,account,stuck}=await world(), request=op(901,"calendar-event","event");
  await stuck(request);
  const observed=await s.db.first("SELECT * FROM provider_operations WHERE account_id=? AND operation_id=?",account,request.operationID);
  await s.db.run("UPDATE provider_operations SET state='running',lease=?,lease_until=? WHERE account_id=? AND operation_id=?",
    "new-worker",s.now()+30_000,account,request.operationID);
  assert.equal(await settleOperation(s.deps,vault,account,request.operationID,412,"fixture",observed),false);
  const current=await s.db.first("SELECT * FROM provider_operations WHERE account_id=? AND operation_id=?",account,request.operationID);
  assert.equal(current.state,"running");
  assert.equal(await settleOperation(s.deps,vault,account,request.operationID,412,"fixture",current),true);
});

test("account selection reaches a second account beyond the former candidate window", async () => {
  const {s,vault,account,other,stuck,handlers,sent}=await world();
  for (let i=0;i<130;i++) await stuck(op(2000+i,`item-${i}`),account);
  const later=op(3000,"other");
  await stuck(later,other);
  s.advance(SWEEP_AFTER+1);
  await sweepStaleOperations(s.deps,vault,handlers);
  assert.ok(sent.includes(later.operationID));
});

test("a stale observation cannot settle a claimed, dispatched, unknown or unproven operation", async () => {
  const { rejectStale } = await import("../src/provider-operation.js");
  const { s, vault, account, stuck, run } = await world();
  const first = op(1, "item");
  await stuck(first);
  const row = () => s.db.first("SELECT * FROM provider_operations WHERE account_id=? AND operation_id=?", account, first.operationID);
  const pending = await row();
  const close = (provider = "mail") => rejectStale(s.deps, vault, provider, pending);
  assert.equal(await close(), null);
  s.advance(1);
  await run(true, op(2, "item"));
  assert.equal(await close("mail-draft"), null);
  assert.equal(await close("unknown"), null);
  const set = (state, lease, dispatch) => s.db.run("UPDATE provider_operations SET state=?,lease=?,dispatch_cipher=? WHERE account_id=? AND operation_id=?", state, lease, dispatch, account, first.operationID);
  for (const values of [["running", "live", null], ["uncertain", "held", "sealed"], ["pending", null, "sealed"]]) {
    await set(...values);
    assert.equal(await close(), null);
    assert.equal((await row()).state, values[0]);
  }
  await set("pending", null, null);
  const results = await Promise.all([close(), close()]);
  assert.equal(results.filter(r => r?.status === 412).length, 1);
  assert.equal((await row()).request_cipher, pending.request_cipher);
  assert.equal(await close(), null);
});
