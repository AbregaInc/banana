import { test } from "node:test";
import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { sqlitePort } from "../src/adapters/spaces-sqlite.js";
import { spaceLimits } from "../src/space-budget.js";
import { snapshotUsage } from "../src/space-snapshots.js";
import { CATALOG } from "../src/catalog.js";
import { sync, read, reset, wipe, exportRows, usage, MOST_FIELD_BYTES } from "../src/space.js";
import { setup, device } from "./helpers.js";

const port = () => sqlitePort(new DatabaseSync(":memory:"));
const now = Date.UTC(2026, 9, 19);
const clock = n => (now + n) + ".0000.desktop";
const state = "messaging.state", thread = "messaging.thread", action = "messaging.action";
const change = (type, id, n, text = "opaque") =>
  ({ type, id, set: { v: { sealed: text, updatedAt: now + n } }, clocks: { v: clock(n) } });
const extra = id => ({ type: "plan.extra", id, set: { title: "Lunch" }, clocks: { title: clock(1) } });
const latest = spaceLimits({ SPACE_RELAY_SNAPSHOTS: "latest" });
const post = (p, changes, limits = latest, opts = {}) => sync(p, {
  space: "study", now, device: "desktop", platform: "mac", changes, limits, ...opts,
});
const history = p => [...exportRows(p)].filter(r => r.kind === "history");
const meter = (p, type) => snapshotUsage(p).find(row => row.type === type);
function verifyMeter(p) {
  for (const { type, entries, bytes, cutover } of snapshotUsage(p)) {
    const rows = p.exec("SELECT type,id,fields,clocks FROM records WHERE type=? AND seq>?", type, cutover);
    assert.equal(entries, rows.length);
    assert.equal(bytes, rows.reduce((n, r) => n + 128 + Object.values(r).reduce((b, x) => b + Buffer.byteLength(x), 0), 0));
  }
}

test("only derived, whole, blob-free relay snapshots can leave the permanent journal, by opt-in", () => {
  const p = port();
  assert.equal(spaceLimits().snapshots, null);
  assert.throws(() => spaceLimits({ SPACE_RELAY_SNAPSHOTS: "typo" }));
  assert.throws(() => spaceLimits({ SPACE_RELAY_SNAPSHOTS: "latest", SPACE_SNAPSHOT_COUNT: "0" }));
  const old = [change(state, "inbox", 1), change(thread, "chat", 1), change(action, "send", 1)];
  post(p, old, spaceLimits());
  const before = history(p);
  assert.equal(before.length, 3);
  assert.deepEqual(snapshotUsage(p), []);
  const next = old.map(r => change(r.type, r.id, 2, "next"));
  const first = post(p, next);
  assert.equal(first.answer.head, 6);
  assert.equal(first.accepted.length, 3);
  assert.deepEqual(history(p).slice(0, 3), before);
  assert.equal(history(p)[3].type, action);
  assert.equal(history(p).length, 4);
  assert.deepEqual(snapshotUsage(p).map(r => r.type).sort(), [state, thread]);
  for (const { type, cutover } of snapshotUsage(p)) {
    const entry = CATALOG.get(type);
    assert.equal(entry.tier, "T1");
    assert.equal(entry.merge, "whole");
    assert.equal(entry.blobs, undefined);
    assert.equal(cutover, 3);
  }
  verifyMeter(p);
  reset(p);
  const replay = post(p, next);
  assert.equal(replay.accepted.length, 0);
  assert.equal(replay.answer.applied.length, 3);
  assert.equal(replay.answer.head, 6);
  post(p, [change(thread, "chat", 3, "戻る")], spaceLimits());
  verifyMeter(p);
  assert.equal(history(p)[4].before.fields.v.sealed, "next");
  post(p, [change(thread, "chat", 4, "again")]);
  assert.equal(history(p).length, 5);
  assert.equal(usage(p).snapshots.length, 2);
  verifyMeter(p);
  wipe(p, { space: "study", now });
  assert.deepEqual(snapshotUsage(p), []);
  assert.deepEqual([...exportRows(p)], []);
});

test("both capacity directions are isolated, including receipt claims, same-batch updates and offline peers", () => {
  const p = port();
  const limits = { ...latest, historyCount: 2, snapshots: { count: 1, bytes: 1000 } };
  const a = change(thread, "a", 1), b = change(thread, "b", 2);
  const inbox = change(state, "inbox", 2);
  const send = change(action, "claim", 3);
  const result = post(p, [a, b, inbox, send, extra("saved"), change(thread, "a", 4), extra("full")], limits);
  assert.deepEqual(result.answer.rejected, [
    { type: thread, id: "b", reason: "storage_limit", budget: "snapshot" },
    { type: "plan.extra", id: "full", reason: "storage_limit" },
  ]);
  assert.equal(result.answer.head, 5);
  assert.equal(read(p, thread, "a").v.updatedAt, now + 4);
  assert.equal(read(p, thread, "b"), null);
  assert.equal(post(p, [send, change(state, "inbox", 5)], limits).answer.head, 6);
  const del = { type: thread, id: "a", delete: clock(6) };
  assert.equal(post(p, [del], limits).answer.head, 7);
  assert.equal(post(p, [a, del], limits).answer.head, 7);
  assert.equal(read(p, thread, "a"), null);
  assert.equal(post(p, [b], limits).answer.rejected.length, 1);
  verifyMeter(p);
  const get = since => post(p, [], limits, { since, pageRecords: 1, device: "peer" }).answer;
  const pages = [];
  for (let r = get(0); ; r = get(r.next)) {
    pages.push(...r.changes);
    if (!r.more) break;
    assert.ok(pages.length < 5);
  }
  assert.deepEqual(pages.map(r => r.seq), [3, 4, 6, 7]);
  assert.equal(pages.at(-1).deleted, clock(6));
  assert.deepEqual(history(p).map(r => r.seq), [3, 4]);
  assert.equal(post(p, [change(thread, "a", 7)], limits).answer.head, 8);
  assert.equal(get(7).changes[0].fields.v.updatedAt, now + 7);
  assert.equal(post(p, [send], limits).answer.head, 8);
  verifyMeter(p);
});

test("byte accounting includes UTF-8, bounded replacements, lowered caps, duplicates and rollback", () => {
  const p = port(), id = "会話🟢";
  post(p, [change(thread, id, 1, "ä")]);
  const charge = meter(p, thread).bytes;
  const limits = { ...latest, snapshots: { count: 2, bytes: charge + 4 } };
  const result = post(p, [change(thread, id, 2, "東京"), change(thread, id, 3, "東京!"),
    change(thread, id, 4, "ok"), change(thread, "filled", 4), extra("ok")], limits);
  assert.deepEqual(result.answer.rejected.map(r => r.id), [id, "filled"]);
  assert.equal(read(p, thread, id).v.sealed, "ok");
  assert.equal(meter(p, thread).bytes, charge);
  verifyMeter(p);
  const lowered = { ...latest, snapshots: { count: 1, bytes: 1 } };
  assert.equal(post(p, [change(thread, id, 5, "a"), change(thread, id, 6, "ab")], lowered).answer.rejected.length, 1);
  assert.equal(post(p, [change(thread, id, 7, "x".repeat(MOST_FIELD_BYTES))]).answer.rejected[0].reason, "too_large");
  p.exec("CREATE TRIGGER abort_test AFTER INSERT ON history BEGIN SELECT RAISE(ABORT,'abort test'); END");
  assert.throws(() => post(p, [change(thread, id, 8, "rolled back"), extra("fail")]), /abort test/);
  assert.equal(read(p, thread, id).v.sealed, "a");
  verifyMeter(p);
});

test("capacity warnings report only upward crossings without identities or repeated noise on replay", () => {
  const p = port();
  const limits = { ...latest, historyCount: 10, snapshots: { bytes: 100_000, count: 10 } };
  for (let i = 1; i <= 10; i++) {
    const pair = [extra(String(i)), change(thread, String(i), i)];
    const result = post(p, pair, limits);
    const percent = ({ 8: 75, 9: 90, 10: 100 })[i];
    assert.deepEqual(result.pressure, percent ? [{ pool: "history", percent }, { pool: "snapshots", percent }] : undefined);
    assert.equal(result.answer.pressure, undefined);
    assert.equal(post(p, pair, limits).pressure, undefined);
  }
});

test("snapshot accounting adds only one indexed meter read and two initial inserts for 500 keys", () => {
  const p = port();
  const plans = [];
  let calls = 0;
  const watched = {
    transaction: p.transaction,
    exec(sql, ...args) {
      if (/^(SELECT|INSERT|DELETE|UPDATE)/.test(sql) && /snapshot_usage/.test(sql)) calls++;
      if (/^(SELECT|INSERT|DELETE|UPDATE)/.test(sql) && /snapshot_usage|JOIN records r ON r.type/.test(sql)) {
        plans.push({ sql, details: p.exec("EXPLAIN QUERY PLAN " + sql, ...args).map(r => r.detail).join("\n") });
      }
      return p.exec(sql, ...args);
    },
  };
  post(watched, []);
  const changes = Array.from({ length: 500 }, (_, i) => change(thread, "chat" + i, i));
  calls = 0;
  post(watched, changes);
  assert.equal(calls, 3);
  calls = 0;
  post(watched, changes, latest, { since: 500 });
  assert.equal(calls, 1);
  assert.ok(plans.some(p => /SEARCH snapshot_usage USING INDEX/.test(p.details)));
  const lookups = plans.filter(p => p.sql.includes("JOIN records r ON r.type"));
  assert.equal(lookups.length, 2);
  for (const { details } of lookups) assert.match(details, /SEARCH r USING INDEX sqlite_autoindex_records/);
  for (const { details } of plans) assert.doesNotMatch(details, /SCAN (snapshot_usage|records|r\b)|TEMP B-TREE/);
  verifyMeter(p);
});

test("an old client can retry an ambiguous batch and a capable client learns the blocked budget", async () => {
  const s = setup({ spaceLimits: { ...latest, snapshots: { count: 1, bytes: 5000 } } });
  const id = "snapshot-phone";
  s.google.person("sample", "snapshot-owner", "noor@plan.example");
  const { session } = (await s.signIn("sample", device(id))).json;
  const send = (changes, headers = {}) => s.call("POST", "/v2/sync", { session, headers, body: { device: id, changes, since: 0 } });
  const pair = [change(thread, "one", 1), change(thread, "two", 2), change(action, "request", 3), extra("unrelated")];
  s.advance(now - s.deps.now());
  assert.equal((await send(pair)).status, 507);
  const retried = await send(pair, { "x-banana-storage-retry": "1" });
  assert.equal(retried.status, 200);
  assert.deepEqual(retried.json.rejected, [{ type: thread, id: "two", reason: "storage_limit", budget: "snapshot" }]);
  assert.equal(retried.json.head, 3);
  assert.equal(retried.json.applied.length, 3);
  assert.equal((await send([])).json.changes.length, 3);
});

test("a full snapshot pool still accepts batched replacements and keeps edit sequence gaps", () => {
  const p = port();
  const limits = { ...latest, snapshots: { count: 1, bytes: 8192 } };
  post(p, [change(thread, "chat", 1), extra("first")], limits);
  const batch = [change(thread, "chat", 2, "short"), change(thread, "other", 3),
    change(action, "request", 4), change(thread, "chat", 5, "longer"), extra("last")];
  const result = post(p, batch, limits);
  assert.deepEqual(result.answer.rejected, [{ type: thread, id: "other", reason: "storage_limit", budget: "snapshot" }]);
  assert.equal(result.answer.head, 6);
  assert.equal(read(p, thread, "chat").v.sealed, "longer");
  assert.deepEqual(history(p).map(row => row.seq), [2, 4, 6]);
  assert.equal(post(p, batch, limits).answer.head, 6);
  assert.equal(meter(p, thread).entries, 1);
  verifyMeter(p);
});
