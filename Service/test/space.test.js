import { test } from "node:test";
import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { readFileSync } from "node:fs";
import { sqlitePort } from "../src/adapters/spaces-sqlite.js";
import * as space from "../src/space.js";
import { spaceLimits } from "../src/space-budget.js";
import { canonical, merge, visible } from "../src/space.js";
import { fsBlobs } from "../src/adapters/blobs-fs.js";
import { TRASH_BATCH, TRASH_CONCURRENCY, trashBatch, trashStep } from "../src/trash.js";
import { sha256Hex } from "../src/crypto.js";
import { tempDir } from "./helpers.js";

const FIXTURES = JSON.parse(readFileSync(new URL("../../Shared/SyncMergeFixtures.json", import.meta.url), "utf8"));
const NOW = Date.UTC(2026, 9, 19, 12);
const port = () => sqlitePort(new DatabaseSync(":memory:"));
const clock = (ms, counter = 0, device = "phone") => `${String(ms).padStart(13, "0")}.${counter.toString(16).padStart(4, "0")}.${device}`;
const sha = (n) => String(n).repeat(64).slice(0, 64);
const syncAs = (p, changes, { platform = "iphone", device = "phone-0001", since = 0, now = NOW, ...rest } = {}) =>
  space.sync(p, { account: "acc", device, platform, since, changes, now, ...rest });
const rows = (p, sql, ...args) => p.exec(sql, ...args);

test("web display pages keep date order across ties, tombstones, and wrapped records", () => {
  const p = port();
  const type = 'notes.voiceNote';
  assert.deepEqual(space.browse(p, type, '', 2, true), {records: [], next: null});
  const insert = (type, id, value, deleted = null, stamp = clock(NOW)) =>
    p.exec('INSERT INTO records(type,id,fields,clocks,deleted,seq) VALUES(?,?,?,?,?,?)',
      type, id, JSON.stringify(value), JSON.stringify({v:stamp}), deleted, 0);
  insert(type, 'older', {createdAt:11});
  insert(type, 'first', {v:{createdAt:20}});
  insert(type, 'second', {createdAt:20});
  insert(type, 'saved-again', {createdAt:19}, clock(NOW));
  insert(type, 'deleted', {createdAt:30}, clock(NOW + 1));
  const page = space.browse(p, type, '', 1, true);
  assert.deepEqual(page.records.map(r => r.id), ['first']);
  const more = space.browse(p, type, page.next, 3, true);
  assert.deepEqual(more.records.map(r => r.id), ['second','saved-again','older']);
  assert.equal(more.next, null);
  insert('plan.routine', 'disabled', {v:{hour:1,minute:0,enabled:false}});
  insert('plan.routine', 'later', {v:{hour:18,minute:0}});
  insert('plan.routine', 'sooner', {hour:8,minute:0});
  const routines=space.browse(p,'plan.routine','',1,true);
  assert.deepEqual(routines.records.map(r => r.id), ['sooner']);
  assert.deepEqual(space.browse(p,'plan.routine',routines.next,2,true).records.map(r => r.id), ['later']);
});

function permutations(list) {
  if (list.length <= 1) return [list];
  return list.flatMap((x, i) => permutations([...list.slice(0, i), ...list.slice(i + 1)]).map((rest) => [x, ...rest]));
}

const TYPE_FOR = { field: "core.smartSettings", whole: "podcast.progress" };

test("merge fixtures: every order of the changes ends at the same state, pure and through a sync", () => {
  for (const c of FIXTURES.cases) {
    for (const order of permutations(c.changes)) {
      const label = `${c.name}: ${JSON.stringify(order)}`;
      let state = c.start;
      for (const change of order) state = merge(state, { set: {}, clocks: {}, ...change }, c.merge);
      assert.deepEqual({ fields: state.fields, clocks: state.clocks, deleted: state.deleted, visible: visible(state) }, c.expect, label);

      const p = port();
      const type = TYPE_FOR[c.merge];
      const sent = [...(c.start ? [{ set: c.start.fields, clocks: c.start.clocks, delete: c.start.deleted }] : []), ...order];
      for (const change of sent) {
        const { answer } = syncAs(p, [{ type, id: "r", ...change }], { now: 1760000000000 });
        assert.deepEqual(answer.rejected, [], label);
      }
      const { answer } = syncAs(p, [], { now: 1760000000000 });
      const r = answer.changes[0];
      assert.deepEqual({ fields: r.fields, clocks: r.clocks, deleted: r.deleted, visible: visible(r) }, c.expect, `${label} (sync)`);
    }
  }
});

test("canonical JSON sorts keys at every depth and compares as UTF-8, null lowest", () => {
  assert.equal(canonical({ b: 1, a: { d: [3, { z: 1, y: 2 }], c: null } }), '{"a":{"c":null,"d":[3,{"y":2,"z":1}]},"b":1}');
  assert.equal(space.compareText("￿", "\u{1F600}"), -1, "code point order, not UTF-16");
  assert.equal(space.compareValues(null, ""), -1);
  assert.equal(space.compareValues(false, null), 1);
});

function rng(seed) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

function device(name, skew, world) {
  const me = { name, offset: 0, last: "", seen: "", records: new Map(), pending: new Map(), cursor: 0, issued: new Map() };
  const top = (a, b) => (a > b ? a : b);
  const ms = (c) => Number(c.slice(0, 13));
  const counter = (c) => parseInt(c.slice(14, 18), 16);
  me.issue = () => {
    const physical = world.t + skew + me.offset;
    const high = top(me.last, me.seen);
    me.last = !high || physical > ms(high) ? clock(physical, 0, name) : clock(ms(high), counter(high) + 1, name);
    me.issued.set(me.last, me.offset);
    return me.last;
  };
  me.receive = (c) => { if (c) me.seen = top(me.seen, c); };
  const key = (type, id) => `${type}|${id}`;
  me.edit = (type, id, field, value) => {
    const c = me.issue();
    world.edits.push({ key: key(type, id), field, value, clock: c });
    me.records.set(key(type, id), merge(me.records.get(key(type, id)) ?? null, { set: { [field]: value }, clocks: { [field]: c } }));
    const p = me.pending.get(key(type, id)) ?? { type, id, set: {}, clocks: {}, delete: null };
    p.set[field] = value;
    p.clocks[field] = c;
    me.pending.set(key(type, id), p);
  };
  me.remove = (type, id) => {
    const c = me.issue();
    world.edits.push({ key: key(type, id), delete: c });
    me.records.set(key(type, id), merge(me.records.get(key(type, id)) ?? null, { set: {}, clocks: {}, delete: c }));
    const p = me.pending.get(key(type, id)) ?? { type, id, set: {}, clocks: {}, delete: null };
    p.delete = c;
    me.pending.set(key(type, id), p);
  };
  me.request = (withChanges = true) => ({
    since: me.cursor,
    changes: withChanges ? [...me.pending.values()].map((p) => ({ type: p.type, id: p.id, set: { ...p.set }, clocks: { ...p.clocks }, delete: p.delete })) : [],
  });
  me.restamp = (most) => {
    const moved = new Map();
    for (const [c, offset] of [...me.issued]) {
      if (ms(c) <= most) continue;
      const again = clock(ms(c) + me.offset - offset, counter(c), name);
      moved.set(c, again);
      me.issued.delete(c);
      me.issued.set(again, me.offset);
    }
    const map = (c) => moved.get(c) ?? c;
    for (const p of me.pending.values()) {
      for (const f of Object.keys(p.clocks)) p.clocks[f] = map(p.clocks[f]);
      if (p.delete !== null) p.delete = map(p.delete);
    }
    for (const r of me.records.values()) {
      for (const f of Object.keys(r.clocks)) r.clocks[f] = map(r.clocks[f]);
      if (r.deleted !== null) r.deleted = map(r.deleted);
    }
    for (const e of world.edits) { if (e.clock) e.clock = map(e.clock); if (e.delete) e.delete = map(e.delete); }
    me.last = [...me.issued.keys()].reduce(top, "");
  };
  me.take = (answer) => {
    const localNow = world.t + skew + me.offset;
    if (Math.abs(answer.now - localNow) > 30_000) me.offset += answer.now - localNow;
    if (answer.rejected.some((r) => r.reason === "clock")) me.restamp(answer.now + 5 * 60_000);
    for (const a of answer.applied) {
      const p = me.pending.get(key(a.type, a.id));
      Object.values(a.clocks).forEach(me.receive);
      me.receive(a.deleted);
      if (!p) continue;
      for (const f of Object.keys(p.set)) if (a.clocks[f] !== undefined && a.clocks[f] >= p.clocks[f]) { delete p.set[f]; delete p.clocks[f]; }
      if (p.delete !== null && a.deleted !== null && a.deleted >= p.delete) p.delete = null;
      if (!Object.keys(p.set).length && p.delete === null) me.pending.delete(key(a.type, a.id));
    }
    for (const r of answer.changes) {
      Object.values(r.clocks).forEach(me.receive);
      me.receive(r.deleted);
      me.records.set(key(r.type, r.id), merge(me.records.get(key(r.type, r.id)) ?? null, { set: r.fields, clocks: r.clocks, delete: r.deleted }));
    }
    me.cursor = answer.next;
    return answer.more;
  };
  return me;
}

function converge(seed) {
  const random = rng(seed);
  const pick = (list) => list[Math.floor(random() * list.length)];
  const world = { t: NOW, edits: [] };
  const p = port();
  const skews = [0, 4 * 60_000, -4 * 60_000, 7 * 60_000, 90_000];
  const devices = skews.map((s, i) => device(`dev${i}`, s, world));
  const records = Array.from({ length: 20 }, (_, i) => (i < 15 ? ["core.smartSettings", `s${i}`] : ["podcast.progress", `p${i}`]));
  const values = [1, 2, 3, null, "x", "", [2, 1], { b: 1, a: 2 }, true];
  const late = [];
  let refused = 0;
  const page = () => ({ pageRecords: pick([3, 1000]), pageBytes: pick([400, 4 * 1024 * 1024]) });
  const send = (d, request) => {
    const { answer } = space.sync(p, { account: "acc", device: d.name, platform: "iphone", now: world.t, ...request, ...page() });
    assert.deepEqual(answer.rejected.filter((r) => r.reason !== "clock"), [], `seed ${seed}`);
    refused += answer.rejected.length;
    return answer;
  };
  const syncOnce = (d, { lossy }) => {
    let request = d.request();
    for (let pages = 0; pages < 50; pages++) {
      const answer = send(d, request);
      if (lossy && random() < 0.1 && !answer.rejected.length) late.push(request);
      if (lossy && request.changes.length && random() < 0.3) {
        const sent = pick(request.changes);
        d.edit(sent.type, sent.id, pick(Object.keys(sent.set).concat(sent.type === "podcast.progress" ? ["v"] : ["a"])), pick(values));
      }
      if (lossy && random() < 0.2) return;
      if (lossy && random() < 0.1) d.take(send(d, request));
      if (!d.take(answer)) return;
      request = d.request(false);
    }
  };

  for (let step = 0; step < 400; step++) {
    world.t += Math.floor(random() * 20_000);
    const d = pick(devices);
    const r = random();
    const [type, id] = pick(records);
    if (r < 0.55) d.edit(type, id, type === "podcast.progress" ? "v" : pick(["a", "b", "c"]), pick(values));
    else if (r < 0.65) d.remove(type, id);
    else if (r < 0.95) syncOnce(d, { lossy: true });
    else if (late.length) send(d, late.splice(Math.floor(random() * late.length), 1)[0]);
  }
  for (let round = 0; round < 40 && (round < 3 || devices.some((d) => d.pending.size)); round++) {
    world.t += 30_000;
    for (const d of devices) syncOnce(d, { lossy: false });
  }
  for (const d of devices) syncOnce(d, { lossy: false });

  const held = new Map(rows(p, "SELECT type, id, fields, clocks, deleted FROM records")
    .map((r) => [`${r.type}|${r.id}`, canonical({ fields: JSON.parse(r.fields), clocks: JSON.parse(r.clocks), deleted: r.deleted ?? null })]));
  const expected = new Map();
  for (const e of world.edits) {
    const r = expected.get(e.key) ?? { fields: {}, clocks: {}, deleted: null };
    if (e.delete) { if (r.deleted === null || e.delete > r.deleted) r.deleted = e.delete; }
    else if (!(e.field in r.clocks) || e.clock > r.clocks[e.field]) { r.clocks[e.field] = e.clock; r.fields[e.field] = e.value; }
    expected.set(e.key, r);
  }
  assert.deepEqual(held, new Map([...expected].map(([k, r]) => [k, canonical(r)])), `seed ${seed}: the space isn't every edit's sum`);
  for (const d of devices) {
    assert.equal(d.pending.size, 0, `seed ${seed}: ${d.name} still has changes to send`);
    const mine = new Map([...d.records].map(([k, s]) => [k, canonical({ fields: s.fields, clocks: s.clocks, deleted: s.deleted })]));
    assert.deepEqual(mine, held, `seed ${seed}: ${d.name} differs from the space`);
  }
  return { records: held.size, refused };
}

test("convergence: devices with skewed clocks (one refused until it stamps again), offline edits, deletes, lost answers, retries and duplicates end equal to the space", () => {
  let refused = 0;
  for (let seed = 1; seed <= 40; seed++) refused += converge(seed).refused;
  assert.ok(refused > 0, "the fast device was refused for its clock at least once");
});

test("paging: 1,000 records a page, `next` is the last one's seq, `more` until the end", () => {
  const p = port();
  for (let batch = 0; batch < 3; batch++) {
    const changes = Array.from({ length: 400 }, (_, i) => ({ type: "plan.extra", id: `e${batch * 400 + i}`, set: { n: i }, clocks: { n: clock(NOW) } }));
    syncAs(p, changes);
  }
  const first = syncAs(p, []).answer;
  assert.deepEqual([first.head, first.changes.length, first.next, first.more], [1200, 1000, 1000, true]);
  assert.deepEqual(first.changes.slice(0, 2).map((r) => r.seq), [1, 2]);
  const second = syncAs(p, [], { since: first.next }).answer;
  assert.deepEqual([second.changes.length, second.next, second.more], [200, 1200, false]);
  const empty = syncAs(p, [], { since: second.next }).answer;
  assert.deepEqual([empty.changes.length, empty.next, empty.more], [0, 1200, false]);
  assert.equal(syncAs(p, [], { since: 5000 }).answer.changes[0].seq, 1);
});

test("paging: about 4 MB a page, and always at least one record", () => {
  const p = port();
  const big = "x".repeat(200 * 1024);
  for (let i = 0; i < 25; i++) syncAs(p, [{ type: "plan.extra", id: `big${i}`, set: { text: big }, clocks: { text: clock(NOW) } }]);
  const first = syncAs(p, []).answer;
  assert.ok(first.more);
  assert.ok(first.changes.length >= 18 && first.changes.length <= 20, `${first.changes.length} records`);
  assert.ok(JSON.stringify(first.changes).length <= 4.1 * 1024 * 1024);
  let since = first.next, total = first.changes.length;
  for (;;) {
    const page = syncAs(p, [], { since }).answer;
    total += page.changes.length;
    since = page.next;
    if (!page.more) break;
  }
  assert.equal(total, 25);
  assert.equal(syncAs(p, [], { pageBytes: 10 }).answer.changes.length, 1);
});

test("a retry is not a change: no new seq, no history, but `applied` again", () => {
  const p = port();
  const change = { type: "food.meal", id: "m1", set: { title: "Oats", kcal: 300 }, clocks: { title: clock(NOW), kcal: clock(NOW) } };
  space.setConsent(p, "health", { version: "1", at: NOW });
  const first = syncAs(p, [change]);
  assert.equal(first.accepted.length, 1);
  const again = syncAs(p, [change, { ...change, set: { title: "Oats" }, clocks: { title: clock(NOW) } }]);
  assert.deepEqual([again.answer.head, again.accepted.length], [1, 0]);
  assert.deepEqual(again.answer.applied.map((a) => a.clocks.title), [clock(NOW), clock(NOW)]);
  assert.equal(rows(p, "SELECT COUNT(*) AS n FROM history")[0].n, 1);
  const older = syncAs(p, [{ ...change, set: { title: "Muesli" }, clocks: { title: clock(NOW - 1) } }]);
  assert.deepEqual([older.answer.head, older.answer.applied[0].clocks.title], [1, clock(NOW)]);
  syncAs(p, [{ ...change, set: { title: "Porridge" }, clocks: { title: clock(NOW + 1) } }], { device: "mac-0001" });
  const h = rows(p, "SELECT seq, device, before, after FROM history ORDER BY seq");
  assert.deepEqual(h.map((r) => [r.seq, r.device]), [[1, "phone-0001"], [2, "mac-0001"]]);
  assert.equal(h[0].before, null);
  assert.deepEqual(JSON.parse(h[1].before), { fields: { title: "Oats" }, clocks: { title: clock(NOW) } });
  assert.deepEqual(JSON.parse(h[1].after), { fields: { title: "Porridge" }, clocks: { title: clock(NOW + 1) } });
});

test("a clock more than 5 minutes ahead: the whole record is refused, until the device stamps it again; an edit made meanwhile stands", () => {
  const p = port();
  const fast = (ms) => clock(ms + 10 * 60_000, 0, "phone");
  const phone = { type: "plan.extra", id: "e", set: { title: "Phone", note: "salty" }, clocks: { title: fast(NOW), note: fast(NOW) } };
  const first = syncAs(p, [phone]).answer;
  assert.deepEqual([first.rejected, first.applied, first.head, first.now], [[{ type: "plan.extra", id: "e", reason: "clock" }], [], 0, NOW]);
  assert.equal("clamped" in first, false);

  syncAs(p, [{ type: "plan.extra", id: "e", set: { title: "Mac" }, clocks: { title: clock(NOW + 1000, 0, "mac") } }], { device: "mac-0001", platform: "mac", now: NOW + 1000 });
  for (let i = 0; i < 3; i++) assert.deepEqual(syncAs(p, [phone], { now: NOW + 2000 + i }).answer.rejected.map((r) => r.reason), ["clock"]);
  assert.deepEqual([rows(p, "SELECT value FROM meta WHERE key = 'head'")[0].value, rows(p, "SELECT COUNT(*) AS n FROM history")[0].n], ["1", 1]);

  const again = { ...phone, clocks: { title: clock(NOW), note: clock(NOW) } };
  const taken = syncAs(p, [again], { now: NOW + 3000 }).answer;
  assert.deepEqual(taken.rejected, []);
  const r = taken.changes.find((c) => c.id === "e");
  assert.deepEqual([r.fields, r.seq, taken.head], [{ title: "Mac", note: "salty" }, 2, 2]);
  assert.equal(rows(p, "SELECT value FROM meta WHERE key = 'hlc'")[0].value, clock(NOW + 1000, 0, "mac"));
});

test("epoch: the same for the life of a space, new after a wipe", () => {
  const p = port();
  const first = syncAs(p, [{ type: "plan.extra", id: "a", set: { n: 1 }, clocks: { n: clock(NOW) } }]).answer;
  assert.match(first.epoch, /^[0-9a-f]{24}$/);
  assert.equal(syncAs(p, [], { since: 1 }).answer.epoch, first.epoch);
  space.wipe(p, { space: "sp_acc", now: NOW });
  assert.notEqual(rows(p, "SELECT value FROM meta WHERE key = 'epoch'")[0].value, first.epoch);
  assert.throws(() => syncAs(p, [], { since: 1 }), (e) => e.name === "SpaceClosed");
  assert.notEqual(syncAs(port(), []).answer.epoch, first.epoch, "every space its own");
});

test("a pull writes nothing; a request's own records come back in its answer", () => {
  const p = port();
  syncAs(p, [{ type: "plan.extra", id: "a", set: { n: 1 }, clocks: { n: clock(NOW) } }]);
  const meta = () => JSON.stringify(rows(p, "SELECT key, value FROM meta ORDER BY key"));
  const before = meta();
  let writes = 0;
  const watched = { exec: (sql, ...args) => { if (/^\s*(INSERT|UPDATE|DELETE)/i.test(sql)) writes++; return p.exec(sql, ...args); }, transaction: p.transaction };
  syncAs(watched, [], { since: 0 });
  assert.deepEqual([writes, meta()], [0, before]);
  const { answer } = syncAs(p, [{ type: "plan.extra", id: "b", set: { n: 2 }, clocks: { n: clock(NOW + 1) } }], { since: 1 });
  assert.deepEqual(answer.changes.map((c) => [c.id, c.seq, c.fields]), [["b", 2, { n: 2 }]]);
});

test("equal clocks from two devices: the greater value wins in either order", () => {
  const c = clock(NOW, 0, "dup");
  for (const order of [["x", "y"], ["y", "x"]]) {
    const p = port();
    for (const [i, v] of order.entries()) syncAs(p, [{ type: "plan.extra", id: "e", set: { v: { pick: v } }, clocks: { v: c } }], { device: `dev-000${i}` });
    assert.deepEqual(syncAs(p, []).answer.changes[0].fields, { v: { pick: "y" } }, order.join());
  }
});

test('a "__proto__" key inside a value is kept like any other', () => {
  const p = port();
  const value = JSON.parse('{"__proto__": {"x": 1}, "a": 2}');
  assert.equal(canonical(value), '{"__proto__":{"x":1},"a":2}');
  syncAs(p, [{ type: "plan.extra", id: "e", set: { slots: value }, clocks: { slots: clock(NOW) } }]);
  const back = syncAs(p, []).answer.changes[0].fields.slots;
  assert.equal(canonical(back), '{"__proto__":{"x":1},"a":2}');
});

async function trashSpace(n) {
  const p = port();
  const blobs = fsBlobs(tempDir());
  space.setConsent(p, "health", { version: "1", at: NOW });
  const shas = [];
  for (let i = 0; i < n; i++) {
    const h = await sha256Hex(`samples ${i}`);
    await blobs.put(`s/sp_acc/${h}`, [new TextEncoder().encode(`samples ${i}`)], { sha256: h });
    space.recordBlob(p, h, 9, NOW, "health.workout");
    shas.push(h);
  }
  return { p, blobs, shas };
}

test("trash: a batch at a time until done, the next alarm set after each; a failure comes back later, longer each time", async () => {
  const { p, blobs, shas } = await trashSpace(5);
  assert.equal(space.withdrawConsent(p, "health", { space: "sp_acc" }).blobs.length, 5);
  assert.ok(space.trashPending(p));
  const steps = [];
  for (let i = 0; i < 3; i++) steps.push((await trashStep(p, blobs, { now: NOW, limit: 2 })).next);
  assert.deepEqual(steps, [NOW + 1000, NOW + 1000, null]);
  assert.ok(!space.trashPending(p));
  assert.deepEqual(await blobs.list("s/"), []);
  assert.deepEqual(await blobs.list("trash/sp_acc/"), shas.map((h) => `trash/sp_acc/${h}`).sort());

  const again = await trashSpace(1);
  space.withdrawConsent(again.p, "health", { space: "sp_acc" });
  const logs = [];
  const down = { ...again.blobs, move: async () => { throw new Error("R2 down"); } };
  const retries = [];
  for (let i = 0; i < 3; i++) retries.push((await trashStep(again.p, down, { now: NOW, log: (l) => logs.push(l) })).next);
  assert.deepEqual(retries, [NOW + 60_000, NOW + 120_000, NOW + 240_000]);
  assert.match(logs[0], /^trash: batch failed \(Error\), try 1$/);
  assert.deepEqual(await trashStep(again.p, again.blobs, { now: NOW }), { next: null, wiped: false });
  assert.deepEqual([await again.blobs.list("s/"), (await again.blobs.list("trash/")).length], [[], 1]);
});

test("trash: bytes uploaded again come back, whether before, during or after their move", async () => {
  const before = await trashSpace(1);
  space.withdrawConsent(before.p, "health", { space: "sp_acc" });
  space.setConsent(before.p, "health", { version: "1", at: NOW });
  assert.deepEqual(space.recordBlob(before.p, before.shas[0], 9, NOW, "health.workout"), { ok: true, restore: true });
  await trashStep(before.p, before.blobs, { now: NOW });
  assert.deepEqual(await before.blobs.list("s/"), [`s/sp_acc/${before.shas[0]}`]);

  const during = await trashSpace(1);
  space.withdrawConsent(during.p, "health", { space: "sp_acc" });
  const racing = { ...during.blobs, async move(from, to) {
    await during.blobs.move(from, to);
    if (to.startsWith("trash/")) space.recordBlob(during.p, during.shas[0], 9, NOW, "notes.voiceNote");
  } };
  await trashStep(during.p, racing, { now: NOW });
  assert.deepEqual([await during.blobs.list("s/"), await during.blobs.list("trash/")], [[`s/sp_acc/${during.shas[0]}`], []]);

  const after = await trashSpace(1);
  space.withdrawConsent(after.p, "health", { space: "sp_acc" });
  await trashStep(after.p, after.blobs, { now: NOW });
  assert.deepEqual(space.recordBlob(after.p, after.shas[0], 9, NOW, "notes.voiceNote"), { ok: true, restore: true });
  assert.deepEqual(space.recordBlob(after.p, after.shas[0], 9, NOW, "notes.voiceNote"), { ok: true, restore: false });
});

test("a wipe still moving blobs after a day is logged loudly", async () => {
  const { p, blobs } = await trashSpace(3);
  space.wipe(p, { space: "sp_acc", now: NOW });
  const logs = [];
  assert.deepEqual(await trashStep(p, blobs, { now: NOW + 2 * 24 * 3600_000, limit: 2, log: (l) => logs.push(l) }), { next: NOW + 2 * 24 * 3600_000 + 1000, wiped: false });
  assert.match(logs[0], /ALERT a space wipe started 2 day\(s\) ago/);
  await trashStep(p, blobs, { now: NOW, limit: 2 });
  assert.deepEqual(await trashStep(p, blobs, { now: NOW, limit: 2 }), { next: null, wiped: true });
  assert.equal((await blobs.list("trash/sp_acc/")).length, 3);
});

test("trash: wipe and normal trash bound concurrent blobs.move calls to configured concurrency", async () => {
  const delay = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
  const tracked = (inner) => {
    let active = 0;
    let peak = 0;
    return {
      blobs: {
        ...inner,
        async move(from, to) {
          active++;
          if (active > peak) peak = active;
          await delay(5);
          try { await inner.move(from, to); }
          finally { active--; }
        },
      },
      stats: () => ({ active, peak }),
    };
  };

  const normalDefault = await trashSpace(18);
  space.withdrawConsent(normalDefault.p, "health", { space: "sp_acc" });
  const normalDefaultTracked = tracked(normalDefault.blobs);
  const normalResult = await trashBatch(normalDefault.p, normalDefaultTracked.blobs, TRASH_BATCH, NOW);
  assert.deepEqual(normalResult, { moved: 18, more: false, wiped: false, wipingSince: null });
  assert.equal(normalDefaultTracked.stats().active, 0);
  assert.equal(normalDefaultTracked.stats().peak, TRASH_CONCURRENCY);
  assert.equal((await normalDefault.blobs.list("trash/sp_acc/")).length, 18);

  const normalCustom = await trashSpace(10);
  space.withdrawConsent(normalCustom.p, "health", { space: "sp_acc" });
  const normalCustomTracked = tracked(normalCustom.blobs);
  await trashStep(normalCustom.p, normalCustomTracked.blobs, { now: NOW, concurrency: 3 });
  assert.equal(normalCustomTracked.stats().active, 0);
  assert.equal(normalCustomTracked.stats().peak, 3);

  const wipeDefault = await trashSpace(18);
  space.wipe(wipeDefault.p, { space: "sp_acc", now: NOW });
  const wipeDefaultTracked = tracked(wipeDefault.blobs);
  const wipeResult = await trashBatch(wipeDefault.p, wipeDefaultTracked.blobs, TRASH_BATCH, NOW);
  assert.deepEqual(wipeResult, { moved: 18, more: true, wiped: false, wipingSince: NOW });
  assert.equal(wipeDefaultTracked.stats().active, 0);
  assert.equal(wipeDefaultTracked.stats().peak, TRASH_CONCURRENCY);
  assert.equal((await wipeDefault.blobs.list("trash/sp_acc/")).length, 18);

  const wipeCustom = await trashSpace(9);
  space.wipe(wipeCustom.p, { space: "sp_acc", now: NOW });
  const wipeCustomTracked = tracked(wipeCustom.blobs);
  await trashStep(wipeCustom.p, wipeCustomTracked.blobs, { now: NOW, concurrency: 2 });
  assert.equal(wipeCustomTracked.stats().active, 0);
  assert.equal(wipeCustomTracked.stats().peak, 2);
});

test("trash: partial failure drains in-flight workers, untakes failed SHAs, completes sibling restores, and rethrows first error", async () => {
  const { p, blobs, shas } = await trashSpace(6);
  space.withdrawConsent(p, "health", { space: "sp_acc" });
  const ordered = [...shas].sort();
  const [failFirst, failSecond, restoreThird, ...unclaimed] = ordered;

  const defer = () => {
    let resolve;
    let reject;
    const promise = new Promise((res, rej) => { resolve = res; reject = rej; });
    return { promise, resolve, reject };
  };

  const gates = {
    [failFirst]: defer(),
    [failSecond]: defer(),
    [restoreThird]: defer(),
  };
  const started = [];
  let inFlight = 0;
  let reverseMoved = false;
  let reverseFinished = false;

  const racing = {
    ...blobs,
    async move(from, to) {
      inFlight++;
      try {
        if (from.startsWith("trash/")) {
          reverseMoved = true;
          await new Promise((resolve) => setTimeout(resolve, 10));
          await blobs.move(from, to);
          reverseFinished = true;
          return;
        }
        const sha = from.split("/").at(-1);
        started.push(sha);
        if (gates[sha]) await gates[sha].promise;
        await blobs.move(from, to);
        if (sha === restoreThird) space.recordBlob(p, restoreThird, 9, NOW, "notes.voiceNote");
      } finally {
        inFlight--;
      }
    },
  };

  const batchPromise = trashBatch(p, racing, TRASH_BATCH, NOW, 3);
  let settled = false;
  batchPromise.then(() => { settled = true; }, () => { settled = true; });

  while (started.length < 3) await new Promise((resolve) => setTimeout(resolve, 1));
  assert.deepEqual(started, [failFirst, failSecond, restoreThird]);

  const firstErr = new Error("first R2 error");
  const secondErr = new Error("second R2 error");
  gates[failFirst].reject(firstErr);
  await new Promise((resolve) => setTimeout(resolve, 10));
  assert.equal(settled, false);

  gates[failSecond].reject(secondErr);
  await new Promise((resolve) => setTimeout(resolve, 10));
  assert.equal(settled, false);

  gates[restoreThird].resolve();
  await assert.rejects(batchPromise, (err) => err === firstErr);
  assert.equal(inFlight, 0);
  assert.equal(reverseMoved, true);
  assert.equal(reverseFinished, true);
  assert.deepEqual(started, [failFirst, failSecond, restoreThird]);

  const pendingTrash = rows(p, "SELECT sha FROM trash ORDER BY sha").map((r) => r.sha);
  assert.deepEqual(pendingTrash, [failFirst, failSecond, ...unclaimed].sort());
  assert.deepEqual(rows(p, "SELECT sha FROM trashed ORDER BY sha"), []);
  assert.deepEqual(await blobs.list("trash/sp_acc/"), []);
  assert.ok((await blobs.list("s/sp_acc/")).includes(`s/sp_acc/${restoreThird}`));

  const retry = await trashBatch(p, blobs, TRASH_BATCH, NOW, 3);
  assert.deepEqual(retry, { moved: 5, more: false, wiped: false, wipingSince: null });
  assert.deepEqual(await blobs.list("s/sp_acc/"), [`s/sp_acc/${restoreThird}`]);
  assert.deepEqual(await blobs.list("trash/sp_acc/"), [failFirst, failSecond, ...unclaimed].sort().map((h) => `trash/sp_acc/${h}`));
});

test("trash: wipe failure stops claiming new keys and drains in-flight moves before rethrowing", async () => {
  const { p, blobs } = await trashSpace(6);
  space.wipe(p, { space: "sp_acc", now: NOW });
  let inFlight = 0;
  let started = 0;
  let slowSettled = false;
  const firstErr = new Error("wipe R2 error");

  const failing = {
    ...blobs,
    async move(from, to) {
      inFlight++;
      const n = ++started;
      try {
        if (n === 1) {
          await new Promise((resolve) => setTimeout(resolve, 5));
          throw firstErr;
        }
        await new Promise((resolve) => setTimeout(resolve, 25));
        await blobs.move(from, to);
        if (n === 2) slowSettled = true;
      } finally {
        inFlight--;
      }
    },
  };

  await assert.rejects(() => trashBatch(p, failing, TRASH_BATCH, NOW, 3), (err) => err === firstErr);
  assert.equal(inFlight, 0);
  assert.equal(started, 3);
  assert.equal(slowSettled, true);
});

test("trash: concurrent recordBlob restore works across parallel normal-trash moves", async () => {
  const { p, blobs, shas } = await trashSpace(12);
  space.withdrawConsent(p, "health", { space: "sp_acc" });
  const restored = new Set(shas.slice(0, 4));

  const racing = {
    ...blobs,
    async move(from, to) {
      await new Promise((resolve) => setTimeout(resolve, 5));
      await blobs.move(from, to);
      if (to.startsWith("trash/")) {
        const sha = to.split("/").at(-1);
        if (restored.has(sha)) space.recordBlob(p, sha, 9, NOW, "notes.voiceNote");
      }
    },
  };

  const result = await trashBatch(p, racing, TRASH_BATCH, NOW);
  assert.deepEqual(result, { moved: 12, more: false, wiped: false, wipingSince: null });
  assert.deepEqual(await blobs.list("s/sp_acc/"), [...restored].sort().map((h) => `s/sp_acc/${h}`));
  assert.deepEqual(await blobs.list("trash/sp_acc/"), shas.slice(4).sort().map((h) => `trash/sp_acc/${h}`));
});

test("trash: 200-blob batch runs at least 4x faster concurrently than sequentially under simulated R2 latency", async () => {
  const count = TRASH_BATCH;
  const moveLatencyMs = 5;
  const makeSyntheticSpace = () => {
    const p = port();
    space.setConsent(p, "health", { version: "1", at: NOW });
    const store = new Map();
    for (let i = 0; i < count; i++) {
      const h = i.toString(16).padStart(64, "0");
      store.set(`s/sp_acc/${h}`, true);
      space.recordBlob(p, h, 9, NOW, "health.workout");
    }
    let active = 0;
    let peak = 0;
    const blobs = {
      async list(prefix, limit = count) {
        const out = [];
        for (const key of store.keys()) {
          if (key.startsWith(prefix)) {
            out.push(key);
            if (out.length >= limit) break;
          }
        }
        return out;
      },
      async move(from, to) {
        active++;
        if (active > peak) peak = active;
        await new Promise((resolve) => setTimeout(resolve, moveLatencyMs));
        if (store.delete(from)) store.set(to, true);
        active--;
      },
    };
    return { p, blobs, store, stats: () => ({ active, peak }) };
  };

  const sequential = makeSyntheticSpace();
  space.withdrawConsent(sequential.p, "health", { space: "sp_acc" });
  const t0 = performance.now();
  const seqRes = await trashBatch(sequential.p, sequential.blobs, count, NOW, 1);
  const sequentialMs = performance.now() - t0;
  assert.equal(seqRes.moved, count);
  assert.equal(sequential.stats().peak, 1);

  const concurrent = makeSyntheticSpace();
  space.withdrawConsent(concurrent.p, "health", { space: "sp_acc" });
  const t1 = performance.now();
  const concRes = await trashBatch(concurrent.p, concurrent.blobs, count, NOW);
  const concurrentMs = performance.now() - t1;
  assert.equal(concRes.moved, count);
  assert.equal(concurrent.stats().active, 0);
  assert.equal(concurrent.stats().peak, TRASH_CONCURRENCY);
  assert.ok(sequentialMs / concurrentMs >= 4, `expected >= 4x speedup, got ${(sequentialMs / concurrentMs).toFixed(2)}x (${sequentialMs.toFixed(1)}ms vs ${concurrentMs.toFixed(1)}ms)`);

  const wipeConcurrent = makeSyntheticSpace();
  space.wipe(wipeConcurrent.p, { space: "sp_acc", now: NOW });
  const t2 = performance.now();
  const wipeRes = await trashBatch(wipeConcurrent.p, wipeConcurrent.blobs, count, NOW);
  const wipeMs = performance.now() - t2;
  assert.equal(wipeRes.moved, count);
  assert.equal(wipeConcurrent.stats().active, 0);
  assert.equal(wipeConcurrent.stats().peak, TRASH_CONCURRENCY);
  assert.ok(sequentialMs / wipeMs >= 4, `expected >= 4x wipe speedup, got ${(sequentialMs / wipeMs).toFixed(2)}x (${sequentialMs.toFixed(1)}ms vs ${wipeMs.toFixed(1)}ms)`);
});

test("checks: unknown types, bad changes, hub-only types, the 256 KB cap", () => {
  const p = port();
  const c = clock(NOW);
  const { answer } = syncAs(p, [
    { type: "nope.thing", id: "x", set: { a: 1 }, clocks: { a: c } },
    { type: "plan.extra", id: "", set: { a: 1 }, clocks: { a: c } },
    { type: "plan.extra", id: "x", set: { a: 1 }, clocks: {} },
    { type: "plan.extra", id: "x", set: { a: 1 }, clocks: { a: "yesterday" } },
    { type: "plan.extra", id: "x", set: {}, clocks: { a: c } },
    { type: "plan.extra", id: "x", set: { a: { $blob: "nothex" } }, clocks: { a: c } },
    { type: "podcast.progress", id: "x", set: { position: 1 }, clocks: { position: c } },
    { type: "core.hubStatus", id: "x", set: { v: 1 }, clocks: { v: c } },
    { type: "plan.extra", id: "big", set: { a: "x".repeat(256 * 1024) }, clocks: { a: c } },
    "not a change",
  ], { platform: "mac" });
  assert.deepEqual(answer.rejected.map((r) => r.reason), ["unknown_type", "bad", "bad", "bad", "bad", "bad", "bad", "hub_only", "too_large", "bad"]);
  assert.deepEqual([answer.head, answer.applied.length], [0, 0]);
  assert.deepEqual(syncAs(p, [{ type: "core.hubStatus", id: "x", set: { v: 1 }, clocks: { v: c } }]).answer.rejected, []);
});

test("blobs: a patch naming a blob not in the index is rejected until the blob is recorded", () => {
  const p = port();
  const ref = { $blob: sha(1), size: 3, ext: "jpg" };
  const change = { type: "notes.voiceNote", id: "n", set: { audio: ref }, clocks: { audio: clock(NOW) } };
  assert.deepEqual(syncAs(p, [change]).answer.rejected, [{ type: "notes.voiceNote", id: "n", reason: "blob_missing" }]);
  space.recordBlob(p, sha(1), 3, NOW, "notes.voiceNote");
  space.recordBlob(p, sha(1), 999, NOW + 1, "notes.voiceNote");
  assert.deepEqual(syncAs(p, [change]).answer.rejected, []);
  assert.deepEqual(rows(p, "SELECT sha, size FROM blobs"), [{ sha: sha(1), size: 3 }]);
});

test("consent: T2 needs it, in the same transaction; withdrawing deletes T2 and its history and frees its blobs", () => {
  const p = port();
  const c = clock(NOW);
  const meal = { type: "food.meal", id: "m", set: { title: "Oats", photo: { $blob: sha(1) } }, clocks: { title: c, photo: c } };
  const listen = { type: "podcast.listen", id: "l", set: { route: { $blob: sha(2) }, shared: { $blob: sha(3) } }, clocks: { route: c, shared: c } };
  const workout = { type: "health.workout", id: "w", set: { samples: { $blob: sha(3) } }, clocks: { samples: c } };
  for (const n of [2, 3]) space.recordBlob(p, sha(n), n, NOW, "podcast.listen");
  assert.deepEqual(space.recordBlob(p, sha(1), 1, NOW, "food.mealPhoto"), { ok: false, reason: "consent" }, "a T2 blob needs the yes");

  const refused = syncAs(p, [meal, listen]).answer;
  assert.deepEqual(refused.rejected, [{ type: "food.meal", id: "m", reason: "consent" }]);
  assert.deepEqual(refused.consents, { health: false });

  space.setConsent(p, "health", { version: "1", at: NOW, device: "phone-0001" });
  assert.deepEqual(space.recordBlob(p, sha(1), 1, NOW, "food.mealPhoto"), { ok: true, restore: false });
  space.recordBlob(p, sha(5), 5, NOW, "health.workout");
  space.recordBlob(p, sha(3), 3, NOW, "health.workout");
  const taken = syncAs(p, [meal, workout]).answer;
  assert.deepEqual([taken.rejected, taken.consents], [[], { health: true }]);
  syncAs(p, [{ ...meal, set: { title: "Porridge" }, clocks: { title: clock(NOW + 1) } }]);
  assert.deepEqual(space.counts(p), { "podcast.listen": 1, "food.meal": 1, "health.workout": 1 });

  const withdrawn = space.withdrawConsent(p, "health", { space: "sp_acc" });
  assert.deepEqual({ ...withdrawn, blobs: withdrawn.blobs.sort() }, { records: 2, blobs: [sha(1), sha(5)] });
  assert.deepEqual(space.counts(p), { "podcast.listen": 1 });
  assert.deepEqual(rows(p, "SELECT type FROM history"), [{ type: "podcast.listen" }]);
  assert.deepEqual(rows(p, "SELECT sha FROM blobs ORDER BY sha").map((r) => r.sha), [sha(2), sha(3)]);
  assert.deepEqual(space.trashList(p, 10), { space: "sp_acc", wiping: null, shas: [sha(1), sha(5)] });

  const after = syncAs(p, [{ ...meal, set: { title: "Again" }, clocks: { title: clock(NOW + 5) } }]).answer;
  assert.deepEqual([after.rejected.map((r) => r.reason), after.consents], [["consent"], { health: false }]);
  assert.deepEqual(space.withdrawConsent(p, "health", { space: "sp_acc" }), { records: 0, blobs: [] });
  space.setConsent(p, "health", { version: "1", at: NOW + 9 });
  space.setConsent(p, "health", { version: "1", at: NOW + 99 });
  assert.equal(rows(p, "SELECT at FROM consent")[0].at, NOW + 9);
});

test('keep "latest": a new Health snapshot sends the one before to the trash, unless something else names it', () => {
  const p = port();
  space.setConsent(p, "health", { version: "1", at: NOW });
  for (const n of [1, 2, 3, 4]) space.recordBlob(p, sha(n), n, NOW, "health.snapshot");
  const snapshot = (n, ms) => ({ type: "health.snapshot", id: "hub", set: { v: { $blob: sha(n), ext: "json" } }, clocks: { v: clock(ms) } });

  syncAs(p, [snapshot(1, NOW)], { space: "sp_acc" });
  const second = syncAs(p, [snapshot(2, NOW + 1)], { space: "sp_acc" });
  assert.equal(second.trashed, 1);
  assert.deepEqual(space.trashList(p, 10), { space: "sp_acc", wiping: null, shas: [sha(1)] });
  assert.deepEqual(rows(p, "SELECT sha FROM blobs ORDER BY sha").map((r) => r.sha), [sha(2), sha(3), sha(4)]);
  assert.equal(rows(p, "SELECT COUNT(*) AS n FROM history WHERE type = 'health.snapshot'")[0].n, 2);

  syncAs(p, [{ type: "health.workout", id: "w", set: { samples: { $blob: sha(3) } }, clocks: { samples: clock(NOW) } }], { space: "sp_acc" });
  syncAs(p, [snapshot(3, NOW + 2)], { space: "sp_acc" });
  assert.equal(syncAs(p, [snapshot(4, NOW + 3)], { space: "sp_acc" }).trashed, 0);
  assert.deepEqual(space.trashList(p, 10).shas, [sha(1), sha(2)]);
  assert.equal(syncAs(p, [snapshot(1, NOW - 5)], { space: "sp_acc" }).trashed, 0);
  syncAs(p, [{ type: "health.workout", id: "w", set: { samples: { $blob: sha(4) } }, clocks: { samples: clock(NOW + 9) } }], { space: "sp_acc" });
  assert.ok(rows(p, "SELECT 1 FROM blobs WHERE sha = ?", sha(3)).length, "the workout's old samples stay");
});

test("the change stream entries: T1 with its day and nothing else, T2 bare", () => {
  const p = port();
  space.setConsent(p, "health", { version: "1", at: NOW });
  const c = clock(NOW);
  const { accepted } = syncAs(p, [
    { type: "plan.extra", id: "e", set: { day: "2026-10-19", title: "Swim" }, clocks: { day: c, title: c } },
    { type: "food.meal", id: "m", set: { date: NOW, title: "Oats" }, clocks: { date: c, title: c } },
    { type: "plan.extra", id: "e", set: {}, clocks: {}, delete: clock(NOW + 1) },
  ]);
  assert.deepEqual(accepted, [
    { type: "plan.extra", op: "create", day: "2026-10-19", fields: {} },
    { type: "food.meal", op: "create" },
    { type: "plan.extra", op: "delete", day: "2026-10-19", fields: {} },
  ]);
});

test("export rows: every record, its history, the blob list and the consents; wipe empties the space", () => {
  const p = port();
  space.recordBlob(p, sha(4), 10, NOW, "notes.voiceNote");
  space.setConsent(p, "health", { version: "1", at: NOW, device: "phone-0001" });
  syncAs(p, [{ type: "plan.extra", id: "e", set: { a: 1 }, clocks: { a: clock(NOW) } }]);
  syncAs(p, [{ type: "plan.extra", id: "e", set: { a: 2 }, clocks: { a: clock(NOW + 1) } }]);
  const out = [...space.exportRows(p, 1)];
  assert.deepEqual(out.map((r) => r.kind), ["record", "history", "history", "blob", "consent"]);
  assert.deepEqual(out[0], { kind: "record", type: "plan.extra", id: "e", fields: { a: 2 }, clocks: { a: clock(NOW + 1) }, deleted: null, seq: 2 });
  assert.deepEqual(out[4], { kind: "consent", consent: "health", version: "1", at: NOW, device: "phone-0001" });

  space.wipe(p, { space: "sp_acc", now: NOW });
  assert.deepEqual([...space.exportRows(p)], []);
  assert.deepEqual(space.trashList(p, 10), { space: "sp_acc", wiping: NOW, shas: [] });
  assert.throws(() => syncAs(p, []), (e) => e.name === "SpaceClosed");
});

test("read and list: the service's own reads of T1 records, deleted ones left out, never T2", () => {
  const p = port();
  syncAs(p, [
    { type: "plan.bookingType", id: "t1", set: { title: "Intro", slug: "intro" }, clocks: { title: clock(NOW - 10), slug: clock(NOW - 10) } },
    { type: "plan.bookingType", id: "t2", set: { title: "Call" }, clocks: { title: clock(NOW - 10) } },
    { type: "core.smartSettings", id: "smart-settings", set: { v: { settings: { excludedCalendarIDs: ["x"] } } }, clocks: { v: clock(NOW - 10) } },
  ]);
  syncAs(p, [{ type: "plan.bookingType", id: "t2", set: {}, clocks: {}, delete: clock(NOW) }]);
  assert.deepEqual(space.read(p, "plan.bookingType", "t1"), { title: "Intro", slug: "intro" });
  assert.equal(space.read(p, "plan.bookingType", "t2"), null);
  assert.equal(space.read(p, "plan.bookingType", "none"), null);
  assert.deepEqual(space.list(p, "plan.bookingType"), [{ id: "t1", fields: { title: "Intro", slug: "intro" } }]);
  assert.deepEqual(space.read(p, "core.smartSettings", "smart-settings").v.settings.excludedCalendarIDs, ["x"]);
  assert.throws(() => space.list(p, "health.workout"));
  assert.throws(() => space.read(p, "nope", "x"));
});

test("counts are kept against the head seq: asked again they cost a meta read, and a change or a withdrawal recomputes them (audit run-1)", () => {
  const p = port();
  const listen = (id, ms) => ({ type: "podcast.listen", id, set: { title: id }, clocks: { title: clock(ms) } });
  syncAs(p, [listen("l1", NOW)]);
  assert.deepEqual(space.counts(p), { "podcast.listen": 1 });
  const kept = JSON.parse(rows(p, "SELECT value FROM meta WHERE key = 'counts'")[0].value);
  assert.deepEqual(kept, { head: rows(p, "SELECT value FROM meta WHERE key = 'head'")[0].value, counts: { "podcast.listen": 1 } });
  assert.deepEqual(space.counts(p), { "podcast.listen": 1 });
  syncAs(p, [listen("l2", NOW + 5)]);
  assert.deepEqual(space.counts(p), { "podcast.listen": 2 });
  assert.equal(JSON.parse(rows(p, "SELECT value FROM meta WHERE key = 'counts'")[0].value).counts["podcast.listen"], 2);
});

test("web status changes for content, not empty pulls, retries, or newer clocks on equal values",()=>{
  const p=port(),types=['plan.routine','notes.voiceNote'];
  const token=()=>space.webStatus(p,types).revisions;
  const initial=token();
  const change={type:'plan.routine',id:'r',set:{name:'Morning'},clocks:{name:clock(NOW)}};
  syncAs(p,[change]);const created=token();assert.notDeepEqual(created,initial);
  syncAs(p,[]);assert.deepEqual(token(),created);
  syncAs(p,[change]);assert.deepEqual(token(),created);
  syncAs(p,[{...change,clocks:{name:clock(NOW,1)}}]);assert.deepEqual(token(),created);
  syncAs(p,[{...change,set:{name:'Evening'},clocks:{name:clock(NOW,2)}}]);const edited=token();assert.notDeepEqual(edited,created);
  syncAs(p,[{type:'plan.routine',id:'r',delete:clock(NOW,3)}]);assert.notDeepEqual(token(),edited);
  assert.deepEqual(space.webStatus(p,['notes.voiceNote']).revisions,{'notes.voiceNote':0});
  const statements=[],observed={...p,exec:(sql,...args)=>{statements.push(sql);return p.exec(sql,...args);}};
  space.webStatus(observed,types);statements.length=0;space.webStatus(observed,types);
  assert.ok(!statements.some(sql=>/FROM records|INSERT|UPDATE|DELETE/i.test(sql)),statements.join('\n'));
});

test("web revisions cover consent purge/regrant and calendar edits without repeated-toggle churn",()=>{
  const p=port();
  space.setConsent(p,'health',{version:'1',at:NOW});
  syncAs(p,[{type:'food.meal',id:'m',set:{name:'Lunch'},clocks:{name:clock(NOW)}}]);
  const before=space.webStatus(p,['food.meal']).revisions;
  space.withdrawConsent(p,'health');space.setConsent(p,'health',{version:'1',at:NOW});
  assert.notDeepEqual(space.webStatus(p,['food.meal']).revisions,before);
  syncAs(p,[{type:'core.smartSettings',id:'smart-settings',set:{v:{calendarIDsAreGoogle:true,settings:{excludedCalendarIDs:[],mutedCalendarIDs:[]}}},clocks:{v:clock(NOW)}}]);
  const initial=space.webStatus(p,['core.smartSettings']).revisions;
  const request={calendarID:'example-calendar',preference:'notifications',enabled:false,now:NOW+1000};
  space.setCalendarPreference(p,request);const changed=space.webStatus(p,['core.smartSettings']).revisions;
  assert.notDeepEqual(changed,initial);
  space.setCalendarPreference(p,request);assert.deepEqual(space.webStatus(p,['core.smartSettings']).revisions,changed);
});

const DAY_MS = 24 * 60 * 60 * 1000;
const listenChange = (id, blob, ms) => ({ type: "podcast.listen", id, set: { route: { $blob: blob, size: 9, ext: "route" } }, clocks: { route: clock(ms) } });

test("uploaded bytes no record names go to the trash after the wait; named bytes and fresh uploads stay", async () => {
  const p = port();
  const dir = tempDir();
  const blobs = fsBlobs(dir);
  const h = [null];
  for (const n of [1, 2, 3]) {
    h[n] = await sha256Hex(`route ${n}`);
    assert.ok(await blobs.put(`s/sp_acc/${h[n]}`, [new TextEncoder().encode(`route ${n}`)], { sha256: h[n] }));
    space.recordBlob(p, h[n], n, NOW, "podcast.listen", "sp_acc");
  }
  assert.equal(syncAs(p, [listenChange("l1", h[1], NOW)]).answer.rejected.length, 0);
  space.recordBlob(p, h[3], 3, NOW + space.UNNAMED_GRACE - DAY_MS, "podcast.listen", "sp_acc");
  assert.deepEqual(space.collectUnnamed(p, NOW + space.UNNAMED_GRACE - 1), { trashed: 0, next: NOW + space.UNNAMED_GRACE });
  const due = space.collectUnnamed(p, NOW + space.UNNAMED_GRACE);
  assert.deepEqual(due, { trashed: 1, next: NOW + 2 * space.UNNAMED_GRACE - DAY_MS });
  assert.deepEqual(rows(p, "SELECT sha FROM blobs ORDER BY sha").map((r) => r.sha), [h[1], h[3]].sort());
  await trashStep(p, blobs, { now: NOW + space.UNNAMED_GRACE });
  assert.deepEqual((await blobs.list("s/sp_acc/")).sort(), [`s/sp_acc/${h[1]}`, `s/sp_acc/${h[3]}`].sort());
  assert.deepEqual(await blobs.list("trash/sp_acc/"), [`trash/sp_acc/${h[2]}`]);
  assert.deepEqual(syncAs(p, [listenChange("l2", h[2], NOW + 1)], { now: NOW + space.UNNAMED_GRACE }).answer.rejected.map((r) => r.reason), ["blob_missing"]);
  assert.deepEqual(space.recordBlob(p, h[2], 2, NOW + space.UNNAMED_GRACE, "podcast.listen", "sp_acc"), { ok: true, restore: true });
});

test("a blob a current record names is never collected, even when the index holds no reference for it", () => {
  const p = port();
  space.recordBlob(p, sha(4), 4, NOW, "podcast.listen", "sp_acc");
  syncAs(p, [listenChange("l1", sha(4), NOW)]);
  p.exec("DELETE FROM blob_refs");
  assert.deepEqual(space.collectUnnamed(p, NOW + 10 * space.UNNAMED_GRACE), { trashed: 0, next: null });
  assert.equal(rows(p, "SELECT COUNT(*) AS n FROM blobs")[0].n, 1);
  assert.equal(rows(p, "SELECT COUNT(*) AS n FROM blob_refs WHERE sha = ?", sha(4))[0].n, 1, "the reference is written, so it is not looked at again");
});

test("a space that does not know its own id collects nothing (the trash could not move it)", () => {
  const p = port();
  space.recordBlob(p, sha(5), 5, NOW, "podcast.listen");
  assert.deepEqual(space.collectUnnamed(p, NOW + 10 * space.UNNAMED_GRACE), { trashed: 0, next: null });
  assert.equal(rows(p, "SELECT COUNT(*) AS n FROM blobs")[0].n, 1);
});

test("usage: blobs by type and month, unnamed bytes, record and history sizes", () => {
  const p = port();
  for (const [n, size] of [[1, 100], [2, 300], [3, 200]]) space.recordBlob(p, sha(n), size, NOW, "podcast.listen", "sp_acc");
  space.recordBlob(p, sha(6), 5000, NOW + 40 * DAY_MS, "notes.voiceNote", "sp_acc");
  syncAs(p, [listenChange("l1", sha(1), NOW), listenChange("l2", sha(2), NOW)]);
  const u = space.usage(p);
  assert.deepEqual(u.blobs["podcast.listen"], { count: 3, bytes: 600, median: 200, largest: 300, months: { "2026-10": { count: 3, bytes: 600 } } });
  assert.deepEqual(u.blobs["notes.voiceNote"].months, { "2026-11": { count: 1, bytes: 5000 } });
  assert.deepEqual(u.unnamed, { count: 2, bytes: 5200 });
  assert.equal(u.records["podcast.listen"].count, 2);
  assert.equal(u.history["podcast.listen"].count, 2);
  assert.ok(u.records["podcast.listen"].chars > 0 && u.history["podcast.listen"].chars > 0);
  assert.deepEqual(u.trash, { waiting: 0, moved: 0 });
});

test("a space that only syncs still finds its unnamed bytes: looked at once a day, and it learns its own id", () => {
  const p = port();
  space.recordBlob(p, sha(7), 7, NOW, "podcast.listen");
  assert.equal(space.unnamedDue(p, NOW + 1), NOW + space.UNNAMED_GRACE);
  assert.equal(space.unnamedDue(p, NOW + 2), null, "once a day");
  assert.deepEqual(space.collectUnnamed(p, NOW + space.UNNAMED_GRACE), { trashed: 0, next: null }, "no id yet: nothing moves");
  syncAs(p, [], { space: "sp_acc", now: NOW + space.UNNAMED_GRACE });
  assert.equal(space.collectUnnamed(p, NOW + space.UNNAMED_GRACE).trashed, 1);
});

test("a space being wiped takes no sync and no blob; once wiped for good it stays closed", async () => {
  const p = port();
  syncAs(p, [listenChange("l1", sha(1), NOW)]);
  space.wipe(p, { space: "sp_acc", now: NOW });
  assert.throws(() => syncAs(p, [listenChange("l2", sha(2), NOW)]), (e) => e.name === "SpaceClosed");
  assert.deepEqual(space.recordBlob(p, sha(3), 3, NOW, "podcast.listen", "sp_acc"), { ok: false, reason: "closed" });
});

test("space capacity includes outstanding uploads, accepts retries, and keeps history readable", () => {
  const p = port(), limits={blobCount:2,blobBytes:10,historyCount:1,historyBytes:1024};
  const reserve = (hash,size) => space.reserveBlob(p,hash,size,NOW,"notes.voiceNote","sp_fixture",limits);
  const one = reserve(sha(1),7);
  assert.ok(one.lease);
  assert.equal(reserve(sha(2),5).reason,"storage_limit");
  assert.equal(reserve(sha(1),7).reason,"upload_pending");
  assert.equal(space.hasBlob(p,sha(1)),false);
  assert.equal(space.recordBlob(p,sha(1),7,NOW,"notes.voiceNote","sp_fixture",limits,one.lease).ok,true);
  assert.deepEqual(reserve(sha(1),7),{ok:true,lease:null});
  assert.equal(reserve(sha(2),3).ok,true);
  const edit = {type:"plan.extra",id:"one",set:{title:"first"},clocks:{title:clock(NOW)}};
  assert.equal(syncAs(p,[edit],{limits}).answer.head,1);
  assert.deepEqual(syncAs(p,[edit],{limits}).answer.rejected,[]);
  assert.equal(syncAs(p,[{...edit,id:"two"}],{limits}).answer.rejected[0].reason,"storage_limit");
  assert.equal(space.read(p,"plan.extra","one").title,"first");
  assert.equal(syncAs(p,[{type:"plan.extra",id:"one",delete:clock(NOW,1),set:{},clocks:{}}],{limits}).answer.head,2);
  assert.equal([...space.exportRows(p)].filter(r=>r.kind==="history").length,2);
});

test("Beta alone uses bounded relay windows while retaining prior edits and journaling actions", () => {
  const config = readFileSync(new URL("../wrangler.toml", import.meta.url), "utf8");
  const limitsFor = (section) => {
    const body = config.split("[" + section + "]")[1].split(/^\[/m)[0];
    return spaceLimits(Object.fromEntries([...body.matchAll(/^(SPACE_\w+)\s*=\s*"([^"]+)"/gm)].map(([, key, value]) => [key, value])));
  };
  const beta = limitsFor("env.beta.vars");
  const stable = limitsFor("vars");
  assert.deepEqual(stable, spaceLimits());
  assert.equal(stable.snapshots, null);
  assert.deepEqual(beta, { ...stable, historyBytes: 2 * 1024 ** 3, snapshots: { bytes: 64 * 1024 ** 2, count: 8192 } });
  const p = port();
  const first = { type: "plan.extra", id: "saved", set: { title: "Keep" }, clocks: { title: clock(NOW) } };
  const waiting = { type: "messaging.action", id: "act:waiting",
    set: { v: { v: 1, kid: "k1", sealed: "example", updatedAt: NOW + 1 } }, clocks: { v: clock(NOW + 1) } };
  assert.equal(syncAs(p, [first]).answer.head, 1);
  p.exec("UPDATE space_usage SET edit_bytes=? WHERE singleton=1", stable.historyBytes);
  assert.equal(syncAs(p, [waiting], { limits: stable }).answer.rejected[0].reason, "storage_limit");
  const recovered = syncAs(p, [waiting], { limits: beta }).answer;
  assert.deepEqual(recovered.rejected, []);
  assert.equal(recovered.head, 2);
  assert.equal(syncAs(p, [waiting], { limits: beta }).answer.head, 2);
  assert.equal(space.read(p, first.type, first.id).title, first.set.title);
  assert.deepEqual(space.read(p, waiting.type, waiting.id).v, waiting.set.v);
  assert.equal([...space.exportRows(p)].filter(row => row.kind === "history").length, 2);
  p.exec("UPDATE space_usage SET edit_bytes=? WHERE singleton=1", beta.historyBytes);
  assert.equal(syncAs(p, [{ ...first, id: "more" }], { limits: beta }).answer.rejected[0].reason, "storage_limit");
  const window = { ...waiting, type: "messaging.thread", id: "window" };
  const newer = { ...window, clocks: { v: clock(NOW + 2) }, set: { v: { ...window.set.v, sealed: "replacement" } } };
  assert.equal(syncAs(p, [window, newer], { limits: beta }).answer.applied.length, 2);
  assert.equal(space.read(p, window.type, window.id).v.sealed, "replacement");
  assert.deepEqual([...space.exportRows(p)].filter(row => row.kind === "history").map(row => row.type), [first.type, waiting.type]);
  const regular = port();
  assert.equal(syncAs(regular, [window, newer], { limits: stable }).answer.applied.length, 2);
  assert.equal([...space.exportRows(regular)].filter(row => row.kind === "history").length, 2);
});

test("existing space usage backfills in indexed pages across restarts and concurrent removals", () => {
  const p = port();
  p.exec("CREATE TABLE history(seq INTEGER NOT NULL,type TEXT,id TEXT,device TEXT,at INTEGER,before TEXT,after TEXT)");
  p.exec("CREATE TABLE blobs(sha TEXT PRIMARY KEY,size INTEGER NOT NULL,at INTEGER,type TEXT,tier TEXT)");
  const digest = n => n.toString(16).padStart(64, "0");
  for (let n=1; n<=150; n++) {
    p.exec("INSERT INTO history VALUES(?, 'plan.extra','id','phone',?,NULL,?)", n, NOW, "Crème");
    p.exec("INSERT INTO blobs VALUES(?,?,?,'notes.voiceNote','T1')", digest(n), n, NOW);
  }
  const limits = {blobCount:152,blobBytes:20_000,historyCount:150,historyBytes:50_000};
  assert.ok(space.hasBlob(p,digest(150)));
  assert.equal(rows(p,"SELECT edits FROM space_usage")[0].edits,0);
  assert.equal(space.reserveBlob(p,digest(151),1,NOW,"notes.voiceNote","sp_fixture",limits).reason,"budget_initializing");
  assert.equal(rows(p,"SELECT edits FROM space_usage")[0].edits,64);
  p.exec("DELETE FROM history WHERE seq IN (20,130)");
  p.exec("DELETE FROM blobs WHERE sha IN (?,?)", digest(20), digest(130));
  space.reset(p);
  assert.equal(space.collectUnnamed(p,NOW).next,NOW);
  assert.ok(space.reserveBlob(p,digest(151),1,NOW,"notes.voiceNote","sp_fixture",limits).lease);
  const usage=rows(p,"SELECT * FROM space_usage")[0];
  assert.equal(usage.edits,148);
  assert.equal(usage.edit_bytes,148 * (32 + Buffer.byteLength("plan.extraidphoneCrème")));
  assert.equal(usage.files,148);
  assert.equal(usage.file_bytes,150*151/2-150);
  assert.deepEqual(rows(p,"SELECT files,bytes FROM recycled_usage"),[{files:2,bytes:150}]);
  assert.ok(rows(p,"EXPLAIN QUERY PLAN SELECT seq FROM history WHERE seq>? AND seq<=? ORDER BY seq LIMIT 64",0,150)
    .some(row=>row.detail.includes("history_seq")));
  assert.ok(rows(p,"EXPLAIN QUERY PLAN SELECT sha,size FROM blobs WHERE sha>? AND sha<=? ORDER BY sha LIMIT 64","",digest(150))
    .some(row=>row.detail.includes("INDEX")));
});

test("upload capacity transfers between retained files and outstanding leases without scanning other uploads", () => {
  const p = port(), limits = {blobCount:1,blobBytes:8,historyCount:10,historyBytes:1000};
  let plan = [];
  const original = p.exec;
  p.exec = (sql,...args) => {
    if (sql.includes("JOIN upload_usage p")) plan = original("EXPLAIN QUERY PLAN "+sql,...args).map(row=>row.detail);
    return original(sql,...args);
  };
  const reserve = (digest,at) => space.reserveBlob(p,digest,8,at,"notes.voiceNote","fixture",limits);
  const first = reserve(sha(1),NOW);
  assert.equal(reserve(sha(2),NOW).reason,"storage_limit");
  const replacement = reserve(sha(1),NOW+space.UPLOAD_LEASE);
  assert.ok(replacement.lease);
  assert.notEqual(first.lease,replacement.lease);
  assert.deepEqual(p.exec("SELECT files,bytes FROM upload_usage"),[{files:1,bytes:8}]);
  assert.equal(space.abandonBlob(p,sha(1),replacement.lease,true),true);
  assert.deepEqual(p.exec("SELECT files,bytes FROM upload_usage"),[{files:0,bytes:0}]);
  const restore=reserve(sha(1),NOW+space.UPLOAD_LEASE+1);
  assert.ok(restore.lease);
  assert.deepEqual(p.exec("SELECT files,bytes FROM upload_usage"),[{files:0,bytes:0}]);
  p.exec("UPDATE recycled_files SET expires=? WHERE sha=?", NOW, sha(1));
  space.expireRecycled(p,NOW,1);
  assert.deepEqual(p.exec("SELECT files,bytes FROM upload_usage"),[{files:1,bytes:8}]);
  assert.equal(reserve(sha(2),NOW+space.UPLOAD_LEASE+1).reason,"storage_limit");
  assert.ok(plan.some(detail=>detail.includes("SEARCH blob_uploads USING INDEX")));
  assert.ok(plan.every(detail=>!detail.includes("SCAN")));
});

test("messaging relay whole records accept macos and iphone writers under v, reject plain keys, and tombstone cleanly", () => {
  const p = port();
  const stateClock = clock(NOW, 0, "mac-01");
  const actionClock = clock(NOW + 1, 0, "phone-01");
  const first = syncAs(p, [
    { type: "messaging.state", id: "whatsapp", set: { v: { v: 1, kid: "k1", sealed: "c1", updatedAt: NOW } }, clocks: { v: stateClock } },
    { type: "messaging.thread", id: "wa:hash1", set: { v: { v: 1, kid: "k1", sealed: "c2", updatedAt: NOW } }, clocks: { v: stateClock } },
  ], { platform: "macos", device: "mac-01" });
  assert.deepEqual(first.answer.rejected, []);

  const bad = syncAs(p, [
    { type: "messaging.state", id: "bad", set: { plain: "leak" }, clocks: { plain: stateClock } },
  ], { platform: "macos", device: "mac-01" });
  assert.equal(bad.answer.rejected[0].reason, "bad");

  const second = syncAs(p, [
    { type: "messaging.action", id: "act:a1", set: { v: { v: 1, kid: "k1", sealed: "c3", updatedAt: NOW + 1 } }, clocks: { v: actionClock } },
  ], { platform: "iphone", device: "phone-01", since: 0 });
  assert.deepEqual(second.answer.rejected, []);
  assert.equal(second.answer.changes.length, 3);

  const purge = syncAs(p, [
    { type: "messaging.state", id: "whatsapp", set: {}, clocks: {}, delete: clock(NOW + 2, 0, "mac-01") },
    { type: "messaging.thread", id: "wa:hash1", set: {}, clocks: {}, delete: clock(NOW + 2, 1, "mac-01") },
    { type: "messaging.action", id: "act:a1", set: {}, clocks: {}, delete: clock(NOW + 2, 2, "phone-01") },
  ], { platform: "macos", device: "mac-01", now: NOW + 2 });
  assert.deepEqual(purge.answer.rejected, []);
  assert.equal(space.read(p, "messaging.state", "whatsapp"), null);
  assert.equal(space.list(p, "messaging.thread").length, 0);
  assert.equal(space.list(p, "messaging.action").length, 0);
});

test("desktop peer whole records accept macos and iphone writers under v, reject plain keys, and tombstone cleanly", () => {
  const p = port();
  const hostClock = clock(NOW, 0, "mac-01");
  const clientClock = clock(NOW + 1, 0, "phone-01");
  const first = syncAs(p, [
    { type: "core.desktopPeer", id: "peer:mac-01", set: { v: { v: 1, kid: "k1", sealed: "c1", updatedAt: NOW } }, clocks: { v: hostClock } },
  ], { platform: "macos", device: "mac-01" });
  assert.deepEqual(first.answer.rejected, []);

  const bad = syncAs(p, [
    { type: "core.desktopPeer", id: "peer:bad", set: { plain: "leak" }, clocks: { plain: hostClock } },
  ], { platform: "macos", device: "mac-01" });
  assert.equal(bad.answer.rejected[0].reason, "bad");

  const second = syncAs(p, [
    { type: "core.desktopPeer", id: "peer:phone-01", set: { v: { v: 1, kid: "k1", sealed: "c2", updatedAt: NOW + 1 } }, clocks: { v: clientClock } },
  ], { platform: "iphone", device: "phone-01", since: 0 });
  assert.deepEqual(second.answer.rejected, []);
  assert.equal(second.answer.changes.length, 2);

  const purge = syncAs(p, [
    { type: "core.desktopPeer", id: "peer:mac-01", set: {}, clocks: {}, delete: clock(NOW + 2, 0, "mac-01") },
    { type: "core.desktopPeer", id: "peer:phone-01", set: {}, clocks: {}, delete: clock(NOW + 2, 1, "phone-01") },
  ], { platform: "macos", device: "mac-01", now: NOW + 2 });
  assert.deepEqual(purge.answer.rejected, []);
  assert.equal(space.list(p, "core.desktopPeer").length, 0);
});

test("windowed browse uses SQLite partial indexes on records for food.meal, food.dose, and plan.override", () => {
  const p = port();
  space.setConsent(p, "health", { version: "1", at: NOW });
  const insert = (type, id, value, deleted = null, stamp = clock(NOW)) =>
    p.exec("INSERT INTO records(type,id,fields,clocks,deleted,seq) VALUES(?,?,?,?,?,?)",
      type, id, JSON.stringify(value), JSON.stringify({ v: stamp }), deleted, 0);
  insert("food.meal", "m1", { date: NOW });
  insert("food.dose", "d1", { day: "20261019", date: NOW });
  insert("food.dose", "d2", { date: NOW });
  insert("plan.override", "r|main|2026-10-19", { v: { completed: { at: NOW } } });

  const captured = [];
  const original = p.exec;
  const wrapped = {
    transaction: p.transaction,
    exec(sql, ...args) {
      if (sql.startsWith("SELECT id, fields,")) {
        const plan = original("EXPLAIN QUERY PLAN " + sql, ...args).map(r => r.detail).join("\n");
        captured.push({ sql, plan });
      }
      return original(sql, ...args);
    },
  };

  const mealRes = space.browse(wrapped, "food.meal", "", 100, false, { from: NOW - 1000, to: NOW + 1000 });
  assert.deepEqual(mealRes.records.map(r => r.id), ["m1"]);

  const overrideRes = space.browse(wrapped, "plan.override", "", 100, false, { fromDay: "2026-10-19", toDay: "2026-10-19" });
  assert.deepEqual(overrideRes.records.map(r => r.id), ["r|main|2026-10-19"]);

  const doseRes = space.browse(wrapped, "food.dose", "", 100, false, { fromDay: "2026-10-19", toDay: "2026-10-19", from: NOW - 1000, to: NOW + 1000 });
  assert.deepEqual(doseRes.records.map(r => r.id), ["d1", "d2"]);

  assert.equal(captured.length, 4);
  assert.match(captured[0].plan, /SEARCH records USING INDEX records_web_date/);
  assert.match(captured[1].plan, /SEARCH records USING INDEX records_web_override_day/);
  assert.match(captured[2].plan, /SEARCH records USING INDEX records_web_dose_day/);
  assert.match(captured[3].plan, /SEARCH records USING INDEX records_web_dose_date/);
  for (const item of captured) assert.doesNotMatch(item.plan, /SCAN records\b/);
});

test("windowed browse preserves inPeriod, doseInPeriod, override day, tombstones, and multi-page pagination", async () => {
  const { period, inPeriod, doseInPeriod } = await import("../public/app/assets/health-model.js");
  const p = port();
  space.setConsent(p, "health", { version: "1", at: NOW });
  const insert = (type, id, value, deleted = null, stamp = clock(NOW)) =>
    p.exec("INSERT INTO records(type,id,fields,clocks,deleted,seq) VALUES(?,?,?,?,?,?)",
      type, id, JSON.stringify(value), JSON.stringify({ v: stamp }), deleted, 0);

  const w = period("2026-11-03", "day");
  insert("food.meal", "meal-before", { date: w.start - 1 });
  insert("food.meal", "meal-start", { date: w.start });
  insert("food.meal", "meal-wrapped", { v: { date: w.start + 1000 } });
  insert("food.meal", "meal-end", { date: w.end });
  insert("food.meal", "meal-nodate", { name: "Missing date" });
  insert("food.meal", "meal-deleted", { date: w.start + 2000 }, clock(NOW + 1));
  insert("food.meal", "meal-resurrected", { date: w.start + 3000 }, clock(NOW), clock(NOW));

  const mealPage = space.browse(p, "food.meal", "", 100, false, { from: w.start, to: w.end });
  assert.deepEqual(mealPage.records.map(r => r.id).sort(), ["meal-resurrected", "meal-start", "meal-wrapped"]);
  assert.equal(mealPage.next, null);
  assert.deepEqual(
    space.browse(p, "food.meal", "", 100, false, { from: -1000, to: 1000 }).records.map(r => r.id),
    [],
  );

  insert("food.dose", "dose-day-in-date-out", { day: "20261103", date: w.start - 3600000 });
  insert("food.dose", "dose-day-out-date-in", { day: "20261102", date: w.start + 3600000 });
  insert("food.dose", "dose-wrapped-day", { v: { day: "20261103", date: w.end + 3600000 } });
  insert("food.dose", "dose-no-day-in", { date: w.start + 1000 });
  insert("food.dose", "dose-no-day-out", { date: w.end });
  insert("food.dose", "dose-bad-day-in", { day: "2026-11-03", date: w.start + 2000 });
  insert("food.dose", "dose-deleted", { day: "20261103", date: w.start + 500 }, clock(NOW + 1));
  insert("food.dose", "dose-resurrected", { day: "20261103", date: w.start + 600 }, clock(NOW), clock(NOW));

  const allDoses = space.browse(p, "food.dose", "", 100, false).records;
  const expectedDoseIds = allDoses.filter(r => doseInPeriod(r.fields.v ?? r.fields, w)).map(r => r.id).sort();
  const paginatedDoseIds = [];
  let cursor = "";
  do {
    const page = space.browse(p, "food.dose", cursor, 2, false, { fromDay: w.days[0], toDay: w.days.at(-1), from: w.start, to: w.end });
    assert.ok(page.records.length <= 2);
    paginatedDoseIds.push(...page.records.map(r => r.id));
    cursor = page.next;
  } while (cursor !== null);
  assert.deepEqual(paginatedDoseIds.sort(), expectedDoseIds);
  assert.deepEqual(expectedDoseIds, ["dose-bad-day-in", "dose-day-in-date-out", "dose-no-day-in", "dose-resurrected", "dose-wrapped-day"]);

  insert("plan.override", "r|main|2026-11-02", { v: { skip: {} } });
  insert("plan.override", "r|main|2026-11-03", { v: { completed: { at: w.start } } });
  insert("plan.override", "r|later|2026-11-03", { v: { skip: {} } });
  insert("plan.override", "r|del|2026-11-03", { v: { skip: {} } }, clock(NOW + 1));
  insert("plan.override", "r|main|2026-11-04", { v: { skip: {} } });

  const overrideIds = [];
  cursor = "";
  do {
    const page = space.browse(p, "plan.override", cursor, 1, false, { fromDay: "2026-11-03", toDay: "2026-11-03" });
    overrideIds.push(...page.records.map(r => r.id));
    cursor = page.next;
  } while (cursor !== null);
  assert.deepEqual(overrideIds.sort(), ["r|later|2026-11-03", "r|main|2026-11-03"]);
  assert.equal(inPeriod(w.start, w), true);
});

test("windowed browse over 2,000 food.meal and food.dose records completes 1-day and 7-day fetches in 1 page", async () => {
  const { period, inPeriod, doseInPeriod } = await import("../public/app/assets/health-model.js");
  const p = port();
  space.setConsent(p, "health", { version: "1", at: NOW });
  const baseDay = Date.UTC(2026, 9, 19, 12, 0, 0);
  const dayMs = 86_400_000;
  p.transaction(() => {
    for (let i = 0; i < 2000; i++) {
      const daysBack = Math.floor(i / 3);
      const ts = baseDay - daysBack * dayMs + (i % 3) * 3_600_000;
      const d = new Date(ts);
      const ymd = `${d.getUTCFullYear()}${String(d.getUTCMonth() + 1).padStart(2, "0")}${String(d.getUTCDate()).padStart(2, "0")}`;
      p.exec("INSERT INTO records(type,id,fields,clocks,deleted,seq) VALUES(?,?,?,?,?,?)",
        "food.meal", `meal-${String(i).padStart(4, "0")}`, JSON.stringify({ date: ts, name: `Meal ${i}` }), JSON.stringify({ date: clock(NOW) }), null, i);
      const doseFields = i % 10 === 0 ? { date: ts, status: "taken" } : { day: ymd, date: ts, status: "taken" };
      p.exec("INSERT INTO records(type,id,fields,clocks,deleted,seq) VALUES(?,?,?,?,?,?)",
        "food.dose", `dose-${String(i).padStart(4, "0")}`, JSON.stringify(doseFields), JSON.stringify({ date: clock(NOW) }), null, i);
    }
  });

  const allMeals = [];
  let mealPages = 0, cursor = "";
  do {
    const page = space.browse(p, "food.meal", cursor, 100, false);
    allMeals.push(...page.records);
    cursor = page.next;
    mealPages++;
  } while (cursor !== null);
  assert.equal(mealPages, 20);

  const allDoses = [];
  let dosePages = 0;
  cursor = "";
  do {
    const page = space.browse(p, "food.dose", cursor, 100, false);
    allDoses.push(...page.records);
    cursor = page.next;
    dosePages++;
  } while (cursor !== null);
  assert.equal(dosePages, 20);

  for (const mode of ["day", "week"]) {
    const w = period("2026-10-19", mode, 2);
    const mealPage = space.browse(p, "food.meal", "", 100, false, { from: w.start, to: w.end });
    assert.equal(mealPage.next, null);
    assert.deepEqual(
      mealPage.records.map(r => r.id).sort(),
      allMeals.filter(r => inPeriod(r.fields.date, w)).map(r => r.id).sort(),
    );
    const dosePage = space.browse(p, "food.dose", "", 100, false, { fromDay: w.days[0], toDay: w.days.at(-1), from: w.start, to: w.end });
    assert.equal(dosePage.next, null);
    assert.deepEqual(
      dosePage.records.map(r => r.id).sort(),
      allDoses.filter(r => doseInPeriod(r.fields, w)).map(r => r.id).sort(),
    );
  }
});

function fullScanCounts(p) {
  const out = {};
  for (const r of rows(p, "SELECT type, clocks, deleted FROM records")) {
    if (visible({ clocks: JSON.parse(r.clocks), deleted: r.deleted ?? null })) out[r.type] = (out[r.type] ?? 0) + 1;
  }
  return out;
}

test("incremental counts match full visibility scans across creates, updates, deletes, resurrects, rejections, preferences, consent withdrawal, rollback, and wipe", () => {
  const p = port();
  const checkParity = (label) => assert.deepEqual(space.counts(p), fullScanCounts(p), label);

  assert.deepEqual(space.counts(p), {});
  space.setConsent(p, "health", { version: "1", at: NOW });

  syncAs(p, [
    { type: "plan.extra", id: "e1", set: { title: "One" }, clocks: { title: clock(NOW) } },
    { type: "plan.extra", id: "e2", set: { title: "Two" }, clocks: { title: clock(NOW) } },
    { type: "plan.extra", id: "tomb", set: {}, clocks: {}, delete: clock(NOW) },
    { type: "food.meal", id: "m1", set: { title: "Oats" }, clocks: { title: clock(NOW) } },
    { type: "health.workout", id: "w1", set: { title: "Run" }, clocks: { title: clock(NOW) } },
    { type: "core.smartSettings", id: "smart-settings", set: { v: { calendarIDsAreGoogle: true, settings: { excludedCalendarIDs: [], mutedCalendarIDs: [] } } }, clocks: { v: clock(NOW) } },
  ]);
  checkParity("initial creates and tombstone-only create");
  assert.equal(space.counts(p)["plan.extra"], 2);

  syncAs(p, [
    { type: "plan.extra", id: "e1", set: { title: "One updated" }, clocks: { title: clock(NOW + 1) } },
    { type: "plan.extra", id: "e1", set: { title: "One updated" }, clocks: { title: clock(NOW + 1) } },
    { type: "nope.type", id: "bad", set: { a: 1 }, clocks: { a: clock(NOW + 1) } },
    { type: "plan.extra", id: "future", set: { title: "Fast" }, clocks: { title: clock(NOW + 10 * 60_000) } },
  ]);
  checkParity("updates, retries, and rejected changes");

  syncAs(p, [
    { type: "plan.extra", id: "e1", set: {}, clocks: {}, delete: clock(NOW + 2) },
    { type: "plan.extra", id: "e2", set: {}, clocks: {}, delete: clock(NOW + 2) },
  ]);
  checkParity("soft deletes removing type down to zero");
  assert.equal("plan.extra" in space.counts(p), false);

  syncAs(p, [
    { type: "plan.extra", id: "e1", set: { title: "Back" }, clocks: { title: clock(NOW + 3) } },
    { type: "plan.extra", id: "same-batch", set: { title: "Temp" }, clocks: { title: clock(NOW + 3) } },
    { type: "plan.extra", id: "same-batch", set: {}, clocks: {}, delete: clock(NOW + 4) },
  ]);
  checkParity("resurrect after delete and create+delete in same batch");
  assert.equal(space.counts(p)["plan.extra"], 1);

  const pref = { calendarID: "cal-1", preference: "notifications", enabled: false, now: NOW + 5 };
  space.setCalendarPreference(p, pref);
  checkParity("setCalendarPreference change");
  space.setCalendarPreference(p, pref);
  checkParity("setCalendarPreference no-op");

  space.withdrawConsent(p, "health", { space: "sp_acc" });
  checkParity("withdrawConsent removes T2 types");
  assert.equal("food.meal" in space.counts(p), false);
  assert.equal("health.workout" in space.counts(p), false);
  assert.equal(space.counts(p)["core.smartSettings"], 1);

  const beforeRollback = structuredClone(space.counts(p));
  const beforeHead = rows(p, "SELECT value FROM meta WHERE key = 'head'")[0].value;
  let seenCountsWrite = false;
  const failing = {
    exec: (sql, ...args) => {
      if (sql.includes("INSERT INTO meta") && args[0] === "counts") {
        seenCountsWrite = true;
        throw new Error("simulated failure");
      }
      return p.exec(sql, ...args);
    },
    transaction: p.transaction,
  };
  assert.throws(() => syncAs(failing, [{ type: "podcast.listen", id: "rb", set: { title: "Roll" }, clocks: { title: clock(NOW + 6) } }]), /simulated failure/);
  assert.equal(seenCountsWrite, true);
  assert.equal(rows(p, "SELECT value FROM meta WHERE key = 'head'")[0].value, beforeHead);
  assert.deepEqual(space.counts(p), beforeRollback);

  p.exec("INSERT INTO records (type, id, fields, clocks, deleted, seq) VALUES (?, ?, ?, ?, NULL, ?)",
    "podcast.listen", "unknown-writer", '{"title":"raw"}', JSON.stringify({ title: clock(NOW + 7) }), Number(beforeHead) + 1);
  p.exec("UPDATE meta SET value = ? WHERE key = 'head'", String(Number(beforeHead) + 1));
  checkParity("unknown writer advancing head self-heals");

  space.wipe(p, { space: "sp_acc", now: NOW + 8 });
  assert.deepEqual(space.counts(p), {});
  checkParity("wipe clears counts");
});

test("warm space.counts() performs no records scan after sync(), setCalendarPreference(), or withdrawConsent()", () => {
  const p = port();
  space.setConsent(p, "health", { version: "1", at: NOW });
  syncAs(p, [
    { type: "core.smartSettings", id: "smart-settings", set: { v: { calendarIDsAreGoogle: true, settings: { excludedCalendarIDs: [], mutedCalendarIDs: [] } } }, clocks: { v: clock(NOW) } },
    { type: "food.meal", id: "m1", set: { title: "Oats" }, clocks: { title: clock(NOW) } },
  ]);
  assert.deepEqual(space.counts(p), { "core.smartSettings": 1, "food.meal": 1 });

  const assertCountsUsesOnlyMeta = (label, expected) => {
    const queries = [];
    const plans = [];
    const original = p.exec;
    p.exec = (sql, ...args) => {
      queries.push(sql);
      if (/^\s*SELECT/i.test(sql)) {
        plans.push(...original("EXPLAIN QUERY PLAN " + sql, ...args).map((r) => r.detail));
      }
      return original(sql, ...args);
    };
    try {
      assert.deepEqual(space.counts(p), expected, label);
    } finally {
      p.exec = original;
    }
    assert.ok(!queries.some((sql) => /\brecords\b/i.test(sql)), `${label}: unexpected records query: ${queries.join("; ")}`);
    assert.ok(!plans.some((d) => /SCAN\s+records/i.test(d)), `${label}: unexpected table scan: ${plans.join("; ")}`);
    assert.ok(plans.some((d) => /SEARCH\s+meta/i.test(d)), `${label}: expected indexed meta lookup: ${plans.join("; ")}`);
  };

  syncAs(p, [{ type: "podcast.listen", id: "l1", set: { title: "Ep 1" }, clocks: { title: clock(NOW + 1) } }]);
  assertCountsUsesOnlyMeta("after sync create", { "core.smartSettings": 1, "food.meal": 1, "podcast.listen": 1 });

  space.setCalendarPreference(p, { calendarID: "cal-a", preference: "included", enabled: false, now: NOW + 2 });
  assertCountsUsesOnlyMeta("after setCalendarPreference", { "core.smartSettings": 1, "food.meal": 1, "podcast.listen": 1 });

  space.withdrawConsent(p, "health", { space: "sp_acc" });
  assertCountsUsesOnlyMeta("after withdrawConsent", { "core.smartSettings": 1, "podcast.listen": 1 });

  syncAs(p, [{ type: "podcast.listen", id: "l1", set: {}, clocks: {}, delete: clock(NOW + 3) }]);
  assertCountsUsesOnlyMeta("after sync delete", { "core.smartSettings": 1 });
});

test("cold-start space.counts() skips JSON.parse(clocks) when deleted is null and warms meta counts", () => {
  const p = port();
  space.counts(p);
  p.exec("INSERT INTO records (type, id, fields, clocks, deleted, seq) VALUES (?, ?, ?, ?, NULL, ?)",
    "podcast.listen", "alive", '{"title":"a"}', "not-valid-json", 1);
  p.exec("INSERT INTO records (type, id, fields, clocks, deleted, seq) VALUES (?, ?, ?, ?, ?, ?)",
    "podcast.listen", "hidden", '{"title":"b"}', JSON.stringify({ title: clock(NOW) }), clock(NOW + 1), 2);
  p.exec("INSERT INTO records (type, id, fields, clocks, deleted, seq) VALUES (?, ?, ?, ?, ?, ?)",
    "podcast.listen", "resurrected", '{"title":"c"}', JSON.stringify({ title: clock(NOW + 2) }), clock(NOW + 1), 3);
  p.exec("INSERT INTO meta (key, value) VALUES ('head', '3') ON CONFLICT (key) DO UPDATE SET value = excluded.value");
  p.exec("DELETE FROM meta WHERE key = 'counts'");

  assert.deepEqual(space.counts(p), { "podcast.listen": 2 });
  assert.deepEqual(JSON.parse(rows(p, "SELECT value FROM meta WHERE key = 'counts'")[0].value), { head: "3", counts: { "podcast.listen": 2 } });

  syncAs(p, [{ type: "plan.extra", id: "e1", set: { title: "Next" }, clocks: { title: clock(NOW + 3) } }], { since: 3 });
  assert.deepEqual(JSON.parse(rows(p, "SELECT value FROM meta WHERE key = 'counts'")[0].value), { head: "4", counts: { "podcast.listen": 2, "plan.extra": 1 } });
});

test("batched sync executes <= 25 SQL statements for 500 new records, <= 15 for 500 idempotent replays, and uses indexed query plans", () => {
  const digest = (n) => n.toString(16).padStart(64, "0");
  for (const withBlob of [false, true]) {
    const p = port();
    const plans = [];
    let count = 0;
    const watched = {
      transaction: p.transaction,
      exec(sql, ...args) {
        count++;
        if (sql.includes("json_each(?)") && /^\s*(SELECT|DELETE)/i.test(sql)) {
          const plan = p.exec("EXPLAIN QUERY PLAN " + sql, ...args).map((r) => r.detail).join("\n");
          plans.push({ sql, plan });
        }
        return p.exec(sql, ...args);
      },
    };
    syncAs(watched, [], { space: "sp_batch" });
    if (withBlob) {
      p.transaction(() => {
        for (let i = 0; i < 500; i++) space.recordBlob(p, digest(i + 1), 1024, NOW, "notes.voiceNote", "sp_batch");
      });
    }
    const changes = Array.from({ length: 500 }, (_, i) => {
      const c = clock(NOW, i, "phone");
      return withBlob
        ? {
            type: "notes.voiceNote",
            id: `vn-${i}`,
            set: { createdAt: NOW + i, title: `Note ${i}`, audio: { $blob: digest(i + 1), size: 1024, ext: "m4a" } },
            clocks: { createdAt: c, title: c, audio: c },
          }
        : {
            type: "notes.voiceNote",
            id: `vn-${i}`,
            set: { createdAt: NOW + i, title: `Note ${i}` },
            clocks: { createdAt: c, title: c },
          };
    });

    count = 0;
    const first = syncAs(watched, changes, { space: "sp_batch" });
    const newCalls = count;
    assert.deepEqual(first.answer.rejected, []);
    assert.equal(first.answer.applied.length, 500);
    assert.equal(first.answer.head, 500);
    assert.ok(newCalls <= 25, `expected <= 25 port.exec calls for 500 new records (withBlob=${withBlob}), got ${newCalls}`);

    count = 0;
    const replay = syncAs(watched, changes, { since: first.answer.head, space: "sp_batch" });
    const replayCalls = count;
    assert.deepEqual(replay.answer.rejected, []);
    assert.equal(replay.answer.applied.length, 500);
    assert.equal(replay.answer.head, 500);
    assert.equal(replay.accepted.length, 0);
    assert.ok(replayCalls <= 15, `expected <= 15 port.exec calls for 500 idempotent replays (withBlob=${withBlob}), got ${replayCalls}`);

    const recordPlan = plans.find((entry) => entry.sql.includes("JOIN records r"));
    assert.ok(recordPlan, "expected batched records prefetch query");
    assert.match(recordPlan.plan, /SEARCH r USING INDEX sqlite_autoindex_records_1/);
    assert.doesNotMatch(recordPlan.plan, /SCAN r\b/);
    if (withBlob) {
      const blobPlan = plans.find((entry) => entry.sql.includes("JOIN blobs b"));
      assert.ok(blobPlan, "expected batched blobs prefetch query");
      assert.match(blobPlan.plan, /SEARCH b USING COVERING INDEX sqlite_autoindex_blobs_1/);
      assert.doesNotMatch(blobPlan.plan, /SCAN b\b/);
    }
  }
});

test("batched sync merges duplicate (type, id) mutations sequentially and preserves all history rows", () => {
  const p = port();
  const res = syncAs(p, [
    { type: "plan.extra", id: "dup", set: { title: "First", note: "A" }, clocks: { title: clock(NOW, 1), note: clock(NOW, 1) } },
    { type: "plan.extra", id: "dup", set: { title: "Second" }, clocks: { title: clock(NOW, 2) } },
    { type: "plan.extra", id: "dup", set: { title: "Second" }, clocks: { title: clock(NOW, 2) } },
    { type: "plan.extra", id: "dup", set: {}, clocks: {}, delete: clock(NOW, 3) },
    { type: "plan.extra", id: "dup", set: { title: "Back" }, clocks: { title: clock(NOW, 4) } },
  ]);
  assert.deepEqual(res.answer.rejected, []);
  assert.equal(res.answer.head, 4);
  assert.equal(res.answer.applied.length, 5);
  assert.deepEqual(res.accepted.map((a) => a.op), ["create", "update", "delete", "update"]);
  assert.deepEqual(space.read(p, "plan.extra", "dup"), { title: "Back", note: "A" });
  assert.deepEqual(space.counts(p), { "plan.extra": 1 });

  const rec = rows(p, "SELECT fields, clocks, deleted, seq FROM records WHERE type = 'plan.extra' AND id = 'dup'");
  assert.equal(rec.length, 1);
  assert.equal(rec[0].seq, 4);
  assert.deepEqual(JSON.parse(rec[0].fields), { title: "Back", note: "A" });

  const hist = rows(p, "SELECT seq, before, after FROM history ORDER BY seq");
  assert.deepEqual(hist.map((h) => h.seq), [1, 2, 3, 4]);
  assert.equal(hist[0].before, null);
  assert.deepEqual(JSON.parse(hist[1].before).fields, { title: "First" });
  assert.deepEqual(JSON.parse(hist[1].after).fields, { title: "Second" });
  assert.equal(JSON.parse(hist[2].after).deleted, clock(NOW, 3));
  assert.deepEqual(JSON.parse(hist[3].after).fields, { title: "Back" });
});

test("batched sync preserves exact rejection ordering across mixed valid, pre-validation, and in-loop rejections", () => {
  const p = port();
  const c = clock(NOW);
  const res = syncAs(p, [
    { type: "notes.voiceNote", id: "missing-blob", set: { audio: { $blob: sha(9) } }, clocks: { audio: c } },
    { type: "nope.type", id: "u1", set: { a: 1 }, clocks: { a: c } },
    { type: "plan.extra", id: "ok1", set: { title: "Valid 1" }, clocks: { title: c } },
    { type: "plan.extra", id: "big", set: { body: "x".repeat(256 * 1024) }, clocks: { body: c } },
    { type: "plan.extra", id: "fast", set: { title: "Future" }, clocks: { title: clock(NOW + 10 * 60_000) } },
    { type: "food.meal", id: "m1", set: { title: "No consent" }, clocks: { title: c } },
    { type: "plan.extra", id: "ok2", set: { title: "Valid 2" }, clocks: { title: clock(NOW, 1) } },
    "bad-item",
  ], { platform: "mac" });

  assert.deepEqual(res.answer.rejected, [
    { type: "notes.voiceNote", id: "missing-blob", reason: "blob_missing" },
    { type: "nope.type", id: "u1", reason: "unknown_type" },
    { type: "plan.extra", id: "big", reason: "too_large" },
    { type: "plan.extra", id: "fast", reason: "clock" },
    { type: "food.meal", id: "m1", reason: "consent" },
    { type: null, id: null, reason: "bad" },
  ]);
  assert.deepEqual(res.answer.applied.map((a) => a.id), ["ok1", "ok2"]);
  assert.equal(res.answer.head, 2);
});

test("batched sync enforces storage_limit and budget_initializing mid-batch while allowing removing deletes", () => {
  const p = port();
  const limits = { blobCount: 10, blobBytes: 1000, historyCount: 2, historyBytes: 10_000 };
  const first = syncAs(p, [
    { type: "plan.extra", id: "e1", set: { title: "One" }, clocks: { title: clock(NOW, 1) } },
    { type: "plan.extra", id: "e2", set: { title: "Two" }, clocks: { title: clock(NOW, 2) } },
    { type: "plan.extra", id: "e3", set: { title: "Three" }, clocks: { title: clock(NOW, 3) } },
    { type: "plan.extra", id: "e1", set: {}, clocks: {}, delete: clock(NOW, 4) },
  ], { limits });

  assert.deepEqual(first.answer.rejected, [{ type: "plan.extra", id: "e3", reason: "storage_limit" }]);
  assert.deepEqual(first.answer.applied.map((a) => a.id), ["e1", "e2", "e1"]);
  assert.equal(first.answer.head, 3);
  assert.equal(space.read(p, "plan.extra", "e1"), null);
  assert.deepEqual(space.read(p, "plan.extra", "e2"), { title: "Two" });
  assert.equal(rows(p, "SELECT edits FROM space_usage WHERE singleton=1")[0].edits, 3);

  const bytePort = port();
  const smallChange = { type: "plan.extra", id: "b1", set: { title: "A" }, clocks: { title: clock(NOW, 1) } };
  const largeChange = { type: "plan.extra", id: "b2", set: { title: "X".repeat(500) }, clocks: { title: clock(NOW, 2) } };
  const byteRes = syncAs(bytePort, [smallChange, largeChange], {
    limits: { blobCount: 10, blobBytes: 1000, historyCount: 100, historyBytes: 200 },
  });
  assert.deepEqual(byteRes.answer.applied.map((a) => a.id), ["b1"]);
  assert.deepEqual(byteRes.answer.rejected, [{ type: "plan.extra", id: "b2", reason: "storage_limit" }]);
  assert.equal(rows(bytePort, "SELECT edits FROM space_usage WHERE singleton=1")[0].edits, 1);

  const initPort = port();
  initPort.exec("CREATE TABLE records (type TEXT NOT NULL, id TEXT NOT NULL, fields TEXT NOT NULL, clocks TEXT NOT NULL, deleted TEXT, seq INTEGER NOT NULL, PRIMARY KEY (type, id))");
  initPort.exec("CREATE TABLE history (seq INTEGER NOT NULL, type TEXT NOT NULL, id TEXT NOT NULL, device TEXT NOT NULL, at INTEGER NOT NULL, before TEXT, after TEXT NOT NULL)");
  initPort.exec("CREATE TABLE blobs (sha TEXT PRIMARY KEY, size INTEGER NOT NULL, at INTEGER NOT NULL, type TEXT NOT NULL, tier TEXT NOT NULL)");
  initPort.exec("INSERT INTO records VALUES ('plan.extra', 'existing', '{\"title\":\"Keep\"}', ?, NULL, 1)", JSON.stringify({ title: clock(NOW) }));
  for (let n = 1; n <= 130; n++) {
    initPort.exec("INSERT INTO history VALUES (?, 'plan.extra', 'old', 'phone', ?, NULL, '{\"a\":1}')", n, NOW);
  }
  const initRes = syncAs(initPort, [
    { type: "plan.extra", id: "blocked", set: { title: "No" }, clocks: { title: clock(NOW, 1) } },
    { type: "plan.extra", id: "existing", set: {}, clocks: {}, delete: clock(NOW, 2) },
  ]);
  assert.deepEqual(initRes.answer.rejected, [{ type: "plan.extra", id: "blocked", reason: "budget_initializing" }]);
  assert.deepEqual(initRes.answer.applied.map((a) => a.id), ["existing"]);
  assert.equal(space.read(initPort, "plan.extra", "existing"), null);
});

test('batched sync keep "latest" blob replacement handles mid-batch blob_missing, same-batch create+replace, and shared refs', () => {
  const p = port();
  const plans = [];
  const watched = {
    transaction: p.transaction,
    exec(sql, ...args) {
      if (sql.includes("json_each(?)") && (sql.includes("blob_refs") || sql.includes("DELETE FROM blobs"))) {
        const plan = p.exec("EXPLAIN QUERY PLAN " + sql, ...args).map((r) => r.detail).join("\n");
        plans.push({ sql, plan });
      }
      return p.exec(sql, ...args);
    },
  };
  space.setConsent(watched, "health", { version: "1", at: NOW });
  for (const n of [1, 2, 3, 4, 5, 6]) space.recordBlob(watched, sha(n), n * 10, NOW, "health.snapshot", "sp_acc");

  const snap = (id, n, ms) => ({ type: "health.snapshot", id, set: { v: { $blob: sha(n), ext: "json" } }, clocks: { v: clock(ms) } });
  const work = (id, n, ms) => ({ type: "health.workout", id, set: { samples: { $blob: sha(n) } }, clocks: { samples: clock(ms) } });

  syncAs(watched, [snap("hub", 1, NOW)], { space: "sp_acc" });

  const replaced = syncAs(watched, [
    snap("hub", 2, NOW + 1),
    work("w-late", 1, NOW + 2),
  ], { space: "sp_acc" });
  assert.equal(replaced.trashed, 1);
  assert.deepEqual(replaced.answer.applied.map((a) => a.id), ["hub"]);
  assert.deepEqual(replaced.answer.rejected, [{ type: "health.workout", id: "w-late", reason: "blob_missing" }]);
  assert.deepEqual(space.trashList(watched, 10).shas, [sha(1)]);
  assert.equal(rows(watched, "SELECT 1 FROM blob_refs WHERE sha = ?", sha(1)).length, 0);

  const sameBatch = syncAs(watched, [
    snap("hub2", 3, NOW + 3),
    snap("hub2", 4, NOW + 4),
    work("w-gone", 3, NOW + 5),
  ], { space: "sp_acc" });
  assert.equal(sameBatch.trashed, 1);
  assert.deepEqual(sameBatch.answer.rejected, [{ type: "health.workout", id: "w-gone", reason: "blob_missing" }]);
  assert.equal(rows(watched, "SELECT 1 FROM blob_refs WHERE sha = ?", sha(3)).length, 0);
  assert.deepEqual(space.trashList(watched, 10).shas, [sha(1), sha(3)]);

  syncAs(watched, [snap("hub3", 5, NOW + 6)], { space: "sp_acc" });
  const shared = syncAs(watched, [
    work("w-keep", 5, NOW + 7),
    snap("hub3", 6, NOW + 8),
    work("w-also", 5, NOW + 9),
  ], { space: "sp_acc" });
  assert.equal(shared.trashed, 0);
  assert.deepEqual(shared.answer.rejected, []);
  assert.equal(rows(watched, "SELECT 1 FROM blobs WHERE sha = ?", sha(5)).length, 1);
  assert.equal(rows(watched, "SELECT 1 FROM blob_refs WHERE sha = ? AND type = 'health.snapshot' AND id = 'hub3'", sha(5)).length, 0);

  const refPrefetch = plans.find((entry) => entry.sql.includes("JOIN blob_refs r ON r.sha = j.value"));
  assert.ok(refPrefetch, "expected batched blob_refs prefetch");
  assert.match(refPrefetch.plan, /SEARCH r USING INDEX blob_refs_sha/);

  const refDelete = plans.find((entry) => entry.sql.includes("DELETE FROM blob_refs"));
  assert.ok(refDelete, "expected batched blob_refs delete");
  assert.match(refDelete.plan, /SEARCH r USING INDEX blob_refs_sha/);

  const blobDelete = plans.find((entry) => entry.sql.includes("DELETE FROM blobs"));
  assert.ok(blobDelete, "expected batched blobs delete");
  assert.match(blobDelete.plan, /SEARCH blobs USING COVERING INDEX sqlite_autoindex_blobs_1/);
});


test("small edits to large records keep batched SQL parameters bounded and preserve each update", () => {
  const p = port();
  const body = "語".repeat(62000);
  const changes = Array.from({ length: 12 }, (_, i) => ({
    type: "notes.voiceNote", id: String(i), set: { body }, clocks: { body: clock(NOW, i) },
  }));
  for (const change of changes) assert.deepEqual(syncAs(p, [change]).answer.rejected, []);
  const sizes = [];
  const watched = {
    transaction: p.transaction,
    exec(sql, ...args) {
      if (sql.includes("INSERT INTO records") && sql.includes("json_each(?)")) sizes.push(Buffer.byteLength(args[0]));
      return p.exec(sql, ...args);
    },
  };
  const result = syncAs(watched, changes.map(({ type, id }) => ({
    type, id, set: { title: id }, clocks: { title: clock(NOW, 20) },
  })));
  assert.deepEqual(result.answer.rejected, []);
  assert.ok(sizes.length > 1 && sizes.length < changes.length);
  assert.ok(sizes.every(size => size <= 4 * space.MOST_FIELD_BYTES));
  const saved = rows(p, "SELECT id, fields FROM records");
  assert.equal(saved.length, changes.length);
  for (const row of saved) assert.deepEqual(JSON.parse(row.fields), { body, title: row.id });
});
