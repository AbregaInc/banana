import test from "node:test";
import assert from "node:assert/strict";
import { setup, device, DAY, TOKEN_KEY as TOKEN } from "./helpers.js";
import { createVault } from "../src/crypto.js";
import { providerOperation, operationFailure } from "../src/provider-operation.js";
import { sweepStaleOperations, settleOperation, SWEEP_AFTER, SWEEP_BATCH, SWEEP_PER_ACCOUNT, NEVER_REPLAY_UNSENT, interleave, ACCOUNTS_SQL, CANDIDATES_SQL, EARLIER_SQL, SUPERSEDED_SQL } from "../src/operation-sweep.js";
import { DB_BATCH_CHUNK, MAX_GOOGLE_CONCURRENCY } from "../src/pool.js";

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
  assert.match(candidates, /provider_operations_sweep_order/);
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

test("CANDIDATES_SQL query plan uses provider_operations_sweep_order and provider_operations_item with no SCAN", async () => {
  const { s } = await world();
  const plan = (await s.deps.db.all("EXPLAIN QUERY PLAN " + CANDIDATES_SQL, "a", 1, 1, 1, 1, 100))
    .map((r) => r.detail)
    .join("\n");
  assert.match(plan, /SEARCH.*provider_operations_sweep_order/);
  const itemSearches = plan.match(/SEARCH.*provider_operations_item \(account_id=\? AND resource_key=\?/g) ?? [];
  assert.equal(itemSearches.length, 2, `expected 2 indexed provider_operations_item searches, got:\n${plan}`);
  assert.doesNotMatch(plan, /SCAN/);
});

test("blocked and superseded candidates defer through chunked deps.db.batch instead of serial deps.db.run", async () => {
  const { s, vault, account, handlers, stuck, run } = await world();
  const deferredIds = [];
  for (let i = 0; i < 30; i++) {
    const staleOp = op(4000 + i, `sup-${i}`);
    await stuck(staleOp, account);
    deferredIds.push(staleOp.operationID);
  }
  s.advance(1000);
  for (let i = 0; i < 30; i++) {
    assert.equal((await run(true, op(4100 + i, `sup-${i}`), account)).status, 200);
  }
  s.advance(SWEEP_AFTER + 1000);
  for (let i = 0; i < 30; i++) {
    await stuck(op(4200 + i, `blk-${i}`), account);
  }
  s.advance(1000);
  for (let i = 0; i < 30; i++) {
    const blockedOp = op(4300 + i, `blk-${i}`);
    await stuck(blockedOp, account);
    deferredIds.push(blockedOp.operationID);
    await s.deps.db.run(
      "UPDATE provider_operations SET updated_at=? WHERE account_id=? AND operation_id=?",
      s.deps.now() - SWEEP_AFTER - 5000,
      account,
      blockedOp.operationID,
    );
  }
  const batchChunks = [];
  let deferRunCalls = 0;
  let firstCalls = 0;
  const baseDb = s.deps.db;
  const instrumentedDeps = {
    ...s.deps,
    db: {
      all: (...args) => baseDb.all(...args),
      first: (...args) => { firstCalls++; return baseDb.first(...args); },
      run: (sql, ...params) => {
        if (String(sql).includes("SET sweep_after=?")) deferRunCalls++;
        return baseDb.run(sql, ...params);
      },
      batch: (statements) => {
        batchChunks.push(statements.length);
        return baseDb.batch(statements);
      },
    },
  };
  const out = await sweepStaleOperations(instrumentedDeps, vault, handlers);
  assert.deepEqual(out, { replayed: 0, settled: 0, skipped: 0, failed: 0 });
  assert.equal(deferRunCalls, 0);
  assert.deepEqual(batchChunks, [DB_BATCH_CHUNK, 10]);
  assert.equal(firstCalls, 1);
  const expectedSweepAfter = s.deps.now() + SWEEP_AFTER;
  const updated = await baseDb.all(
    "SELECT operation_id, sweep_after FROM provider_operations WHERE account_id=? AND sweep_after=?",
    account,
    expectedSweepAfter,
  );
  assert.equal(updated.length, 60);
  assert.deepEqual(new Set(updated.map((r) => r.operation_id)), new Set(deferredIds));
});

test("disjoint operations replay concurrently up to the cap while same-resource operations stay oldest-first one per sweep", async () => {
  const { s, vault, account, other, stuck, run } = await world();
  await stuck(op(5001, "shared"), account);
  s.advance(1000);
  await stuck(op(5002, "shared"), account);
  for (let i = 0; i < 9; i++) {
    s.advance(100);
    await stuck(op(5010 + i, `a-${i}`), account);
  }
  for (let i = 0; i < 6; i++) {
    s.advance(100);
    await stuck(op(5030 + i, `b-${i}`), other);
  }
  s.advance(SWEEP_AFTER + 1000);
  const sent = [];
  let inFlight = 0;
  let maxInFlight = 0;
  const delayedHandlers = [
    {
      parse: (x) => x?.kind === "label",
      run: async (_d, _v, acct, req) => {
        inFlight++;
        maxInFlight = Math.max(maxInFlight, inFlight);
        sent.push(req.operationID);
        await new Promise((resolve) => setTimeout(resolve, 20));
        inFlight--;
        return run(true, req, acct);
      },
      maxUnsentAge: null,
    },
  ];
  const depsCapped = { ...s.deps, config: { ...s.deps.config, jobGoogleConcurrency: 4 } };
  const first = await sweepStaleOperations(depsCapped, vault, delayedHandlers);
  assert.equal(first.replayed, SWEEP_PER_ACCOUNT + 6);
  assert.ok(maxInFlight >= 2, `expected concurrent replays, got maxInFlight=${maxInFlight}`);
  assert.ok(maxInFlight <= 4, `expected concurrency <= 4, got maxInFlight=${maxInFlight}`);
  assert.ok(sent.includes(op(5001, "shared").operationID));
  assert.ok(!sent.includes(op(5002, "shared").operationID));
  const second = await sweepStaleOperations(depsCapped, vault, delayedHandlers);
  assert.equal(second.replayed, 1);
  assert.equal(sent.at(-1), op(5002, "shared").operationID);

  for (let i = 0; i < 10; i++) {
    s.advance(100);
    await stuck(op(5100 + i, `cap-${i}`), account);
  }
  s.advance(SWEEP_AFTER + 1000);
  maxInFlight = 0;
  const depsOverCap = { ...s.deps, config: { ...s.deps.config, jobGoogleConcurrency: 20 } };
  const third = await sweepStaleOperations(depsOverCap, vault, delayedHandlers);
  assert.equal(third.replayed, 10);
  assert.ok(maxInFlight >= 2, `expected concurrent replays under default cap, got ${maxInFlight}`);
  assert.ok(maxInFlight <= MAX_GOOGLE_CONCURRENCY, `expected cap <= ${MAX_GOOGLE_CONCURRENCY}, got ${maxInFlight}`);
});

test("a throwing handler increments failed without cancelling sibling operations in runPool", async () => {
  const { s, vault, account, stuck, run, rows } = await world();
  for (let i = 0; i < 10; i++) {
    await stuck(op(6000 + i, `iso-${i}`), account);
    s.advance(10);
  }
  s.advance(SWEEP_AFTER + 1000);
  const throwingId = op(6001, "iso-1").operationID;
  const status500Id = op(6004, "iso-4").operationID;
  const handlers = [
    {
      parse: (x) => x?.kind === "label",
      run: async (_d, _v, acct, req) => {
        await new Promise((resolve) => setTimeout(resolve, 10));
        if (req.operationID === throwingId) throw new Error("transient failure");
        if (req.operationID === status500Id) return { status: 500, body: { error: "boom" } };
        return run(true, req, acct);
      },
      maxUnsentAge: null,
    },
  ];
  const out = await sweepStaleOperations(s.deps, vault, handlers);
  assert.deepEqual(out, { replayed: 8, settled: 0, skipped: 0, failed: 2 });
  const allRows = await rows();
  assert.equal(allRows.filter((r) => r.state === "done").length, 8);
  assert.equal(allRows.find((r) => r.operation_id === throwingId).state, "pending");
  assert.equal(allRows.find((r) => r.operation_id === status500Id).state, "pending");
});

test("25-account blocked backlog cuts D1 round trips to bounded candidate fetches plus chunked deferral batches", async () => {
  const s = setup();
  const vault = createVault(TOKEN, s.deps.random);
  const accounts = [];
  for (let a = 0; a < SWEEP_BATCH; a++) {
    const code = `code-${a}`;
    const sub = `sub-${a}`;
    s.google.person(code, sub, `user${a}@example.com`);
    const signed = (await s.signIn(code, device(`phone-${String(a).padStart(4, "0")}`))).json;
    accounts.push({ id: signed.account.id, sub });
  }
  const runFor = (reachable, request, acct) => providerOperation(s.deps, vault, {
    account: acct.id,
    operationID: request.operationID,
    googleSub: acct.sub,
    provider: "test",
    resource: { item: request.item },
    request,
    enabled: async () => true,
    prepare: async () => (reachable ? null : operationFailure(502, "temporarily unavailable")),
    dispatch: async () => ({ status: 200, body: { sent: request.operationID } }),
    reconcile: async () => ({ retry: true }),
  });
  let seq = 1;
  for (let a = 0; a < accounts.length; a++) {
    for (let j = 0; j < 16; j++) {
      await runFor(false, op(seq++, `res-${j}`), accounts[a]);
    }
  }
  s.advance(1000);
  for (let a = 0; a < accounts.length; a++) {
    for (let j = 0; j < 16; j++) {
      assert.equal((await runFor(true, op(seq++, `res-${j}`), accounts[a])).status, 200);
    }
  }
  s.advance(SWEEP_AFTER + 1000);

  const metrics = { all: 0, first: 0, run: 0, batch: 0, batchStatements: 0, maxAllInFlight: 0 };
  let allInFlight = 0;
  const baseDb = s.deps.db;
  const delayMs = 2;
  const wait = () => new Promise((resolve) => setTimeout(resolve, delayMs));
  const instrumentedDeps = {
    ...s.deps,
    db: {
      all: async (...args) => {
        metrics.all++;
        allInFlight++;
        metrics.maxAllInFlight = Math.max(metrics.maxAllInFlight, allInFlight);
        await wait();
        try { return await baseDb.all(...args); }
        finally { allInFlight--; }
      },
      first: async (...args) => { metrics.first++; await wait(); return baseDb.first(...args); },
      run: async (...args) => { metrics.run++; await wait(); return baseDb.run(...args); },
      batch: async (stmts) => { metrics.batch++; metrics.batchStatements += stmts.length; await wait(); return baseDb.batch(stmts); },
    },
  };
  const started = Date.now();
  const out = await sweepStaleOperations(instrumentedDeps, vault, []);
  const elapsedMs = Date.now() - started;

  assert.deepEqual(out, { replayed: 0, settled: 0, skipped: 0, failed: 0 });
  assert.equal(metrics.first, 1);
  assert.equal(metrics.batch, 8);
  assert.equal(metrics.batchStatements, 400);
  assert.ok(metrics.maxAllInFlight >= 2, `expected parallel candidate fetches, got ${metrics.maxAllInFlight}`);
  assert.ok(metrics.maxAllInFlight <= MAX_GOOGLE_CONCURRENCY, `expected candidate fetch cap <= ${MAX_GOOGLE_CONCURRENCY}, got ${metrics.maxAllInFlight}`);
  const totalRoundTrips = metrics.all + metrics.first + metrics.run + metrics.batch;
  assert.ok(totalRoundTrips <= 40, `expected <= 40 total D1 round trips vs >1200 serial baseline, got ${totalRoundTrips}`);
  const estimatedSerialMs = (25 + 400 * 3) * delayMs;
  assert.ok(elapsedMs < estimatedSerialMs / 4, `expected sweep (${elapsedMs}ms) to be >4x faster than serial baseline (${estimatedSerialMs}ms)`);
});
