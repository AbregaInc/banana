import test from "node:test";
import assert from "node:assert/strict";
import { setup, device, DAY, pushToken } from "./helpers.js";
import { fakeGmail } from "./fake-gmail.js";
import { sha256Hex, createVault } from "../src/crypto.js";
import * as box from "../src/mail-mailbox.js";
import {
  createMailbox,
  contentKey,
  contentAAD,
  TEXT_KEY,
  FETCH_CONCURRENCY,
  SENDER_BACKFILL_CONCURRENCY,
  R2_CONCURRENCY,
  ALERT_CLEAR_CONCURRENCY,
} from "../src/mailbox.js";
import { MAX_GOOGLE_CONCURRENCY } from "../src/pool.js";
import { mailContent, CONTENT_BYTES_MOST, CONTENT_FETCH_CONCURRENCY } from "../src/mail-sync.js";
import { sqlitePort } from "../src/adapters/spaces-sqlite.js";
import { DatabaseSync } from "node:sqlite";

const EMAIL = "noor@plan.example";

async function mailbox({ count = 0, labels, config = {}, push = false } = {}) {
  const s = setup({ config });
  s.deps.sleep = async (ms) => s.advance(ms);
  const gmail = fakeGmail();
  Object.assign(s.google, { mailRead: gmail.mailRead, mailMessage: gmail.mailMessage, mailMutation: gmail.mailMutation });
  s.google.person("noor", "sub-noor", EMAIL);
  const phone = (await s.signIn("noor", device("device-phone", { capabilities: ["mail"], ...(push ? { push: pushToken(1) } : {}) }))).json;
  const mac = (await s.signIn("noor", device("device-mac1", { platform: "mac", capabilities: ["mail"], ...(push ? { push: pushToken(2) } : {}) }))).json;
  assert.equal(phone.account.id, mac.account.id);
  await s.db.run("INSERT INTO feature_access VALUES (?,?,1,NULL,?)", phone.account.id, "email", s.now());
  s.google.person("mail-noor", "sub-noor", EMAIL, "mail-noor", { scopes: "https://www.googleapis.com/auth/gmail.modify" });
  assert.equal((await s.signIn("mail-noor", device("device-phone", { capabilities: ["mail"], ...(push ? { push: pushToken(1) } : {}) }), phone.session)).status, 200);
  for (let i = 1; i <= count; i++) gmail.add(`m${i}`, labels?.(i) ?? (i % 3 ? ["INBOX", "UNREAD"] : ["Label_1"]));
  const feed = async (who, { after = null, limit = 500, fresh = false } = {}) =>
    s.call("POST", "/v1/mail/feed", { session: who.session, body: { email: EMAIL, limit, ...(after === null ? {} : { after }), ...(fresh ? { fresh: true } : {}) } });
  const read = (who, id, format = "full", extra = {}) => s.call("POST", "/v1/mail/read", { session: who.session,
    body: { email: EMAIL, resource: "message", id, query: [{ name: "format", value: format }], ...extra } });
  const status = () => s.mailboxes.get("sub-noor").status();
  async function drain(done = async () => false, rounds = 400) {
    for (let i = 0; i < rounds; i++) {
      await s.mailboxes.due();
      if (await done()) return;
      const wakes = Object.values(s.mailboxes.wakes()).filter((w) => w !== null);
      if (!wakes.length) return;
      const next = Math.min(...wakes);
      if (next > s.now()) s.advance(next - s.now());
    }
    if (!(await done())) assert.fail("the mailbox did not settle");
  }
  const settled = async () => {
    const st = await status();
    return st?.complete && st.counts.verify === 0 && st.counts.fetch === 0;
  };
  async function all(who, after = null) {
    const out = [];
    let cursor = after;
    for (;;) {
      const page = await feed(who, { after: cursor, limit: 7 });
      assert.equal(page.status, 200, page.text);
      out.push(...page.json.entries);
      cursor = page.json.cursor;
      if (!page.json.more) return { entries: out, cursor, page: page.json };
    }
  }
  const latest = (entries) => { const m = new Map(); for (const e of entries) m.set(e.id, e); return m; };
  return { s, gmail, phone, mac, feed, read, status, drain, settled, all, latest };
}

test("two devices: every message is downloaded from Google once, and both get the same mailbox", async () => {
  const t = await mailbox({ count: 30 });
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  const phone = t.latest((await t.all(t.phone)).entries), mac = t.latest((await t.all(t.mac)).entries);
  assert.equal(phone.size, 30);
  assert.deepEqual([...phone.values()], [...mac.values()]);
  for (const [id, entry] of phone) assert.deepEqual(entry.labels, [...t.gmail.messages.get(id).labels].sort(), id);
  for (const who of [t.phone, t.mac]) {
    for (const id of phone.keys()) {
      const answer = await t.read(who, id);
      assert.equal(answer.status, 200);
      assert.equal(answer.json.id, id);
      assert.deepEqual(answer.json.labelIds, phone.get(id).labels);
    }
  }
  for (const id of phone.keys()) assert.equal(t.gmail.reads("message", id, "full"), 1, id);
  const profiles = t.gmail.reads("profile");
  assert.equal((await t.s.call("POST", "/v1/mail/read", { session: t.mac.session, body: { email: EMAIL, resource: "profile", query: [] } })).json.emailAddress, EMAIL);
  assert.equal(t.gmail.reads("profile"), profiles);
});

test("an archive applied from history is never undone by a listing that began before it", async () => {
  const t = await mailbox({ count: 5, labels: () => ["INBOX"] });
  assert.equal((await t.feed(t.phone)).status, 200);
  const before = t.gmail.messages.get("m3");
  t.gmail.stale.set("INBOX", [...t.gmail.messages.values()].map((m) => ({ id: m.id, threadId: m.threadId })));
  t.gmail.modify("m3", [], ["INBOX"]);
  t.s.advance(11_000);
  assert.equal((await t.feed(t.phone, { fresh: true })).status, 200);
  await t.drain(async () => { await t.s.mailboxes.due(); return t.settled(); });
  const m3 = t.latest((await t.all(t.mac)).entries).get("m3");
  assert.deepEqual(m3.labels, []);
  assert.ok(Number(m3.history) >= before.hist);
  assert.ok(t.gmail.reads("message", "m3", "minimal") + t.gmail.reads("message", "m3", "full") >= 1, "settled by a read, not the listing");
  for (const id of ["m1", "m2", "m4", "m5"]) assert.deepEqual(t.latest((await t.all(t.mac)).entries).get(id).labels, ["INBOX"]);
});

test("the Inbox comes first: its newest messages are listed and downloaded before any other label", async () => {
  const t = await mailbox({ count: 60, labels: (i) => (i % 2 ? ["INBOX"] : ["Label_1", "SENT"]) });
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  const calls = t.gmail.calls;
  const lists = calls.map((c, i) => ({ ...c, i })).filter((c) => c.resource === "messages");
  assert.equal(lists[0].label, "INBOX");
  const otherList = lists.find((c) => c.label !== "INBOX").i;
  const headReads = calls.map((c, i) => ({ ...c, i })).filter((c) => c.resource === "message" && c.format === "full");
  assert.equal(headReads.length, 30);
  assert.ok(headReads.every((c) => c.i < otherList), "head content before other labels");
});

test("a message a listing skipped is put back in the Inbox by the Inbox check", async () => {
  const t = await mailbox({ count: 8, labels: () => ["INBOX"] });
  t.gmail.skip.set("INBOX", new Set(["m4"]));
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  assert.deepEqual(t.latest((await t.all(t.phone)).entries).get("m4").labels, []);
  t.gmail.skip.clear();
  t.s.advance(10 * 60_000);
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(async () => (t.latest((await t.all(t.phone)).entries).get("m4").labels.length > 0), 50);
  assert.deepEqual(t.latest((await t.all(t.phone)).entries).get("m4").labels, ["INBOX"]);
});

test("a device catches up from zero, then from its cursor, and starts again after the horizon", async () => {
  const t = await mailbox({ count: 12 });
  await t.feed(t.phone);
  await t.drain(t.settled);
  const first = await t.all(t.phone);
  assert.equal(t.latest(first.entries).size, 12);
  assert.equal(first.page.complete, true);
  assert.match(first.page.epoch, /^[0-9a-f]{32}$/);
  assert.deepEqual((await t.all(t.phone, first.cursor)).entries, []);
  t.gmail.add("m13", ["INBOX", "UNREAD"]);
  t.gmail.modify("m1", [], ["UNREAD"]);
  t.gmail.remove("m2");
  t.s.advance(11_000);
  await t.feed(t.phone, { fresh: true });
  await t.drain(t.settled);
  const next = await t.all(t.phone, first.cursor);
  const changes = t.latest(next.entries);
  assert.deepEqual([...changes.keys()].sort(), ["m1", "m13", "m2"]);
  assert.equal(changes.get("m2").deleted, true);
  assert.deepEqual(changes.get("m13").labels, ["INBOX", "UNREAD"]);
  assert.equal(changes.get("m1").labels.includes("UNREAD"), false);
  t.s.advance(31 * DAY);
  await t.feed(t.phone);
  await t.drain(async () => (await t.feed(t.phone, { after: first.cursor })).status === 410, 50);
  assert.equal((await t.feed(t.phone, { after: first.cursor })).status, 410);
  const again = t.latest((await t.all(t.phone)).entries);
  assert.equal(again.has("m2"), false);
  assert.equal(again.size, 12);
});

test("a change made on the phone reaches the Mac with Gmail's own position", async () => {
  const t = await mailbox({ count: 4 });
  await t.feed(t.phone);
  await t.drain(t.settled);
  const mac = await t.all(t.mac);
  const operation = await t.s.call("POST", "/v1/mail/operation", { session: t.phone.session,
    body: { email: EMAIL, id: "m1", action: "modify", add: [], remove: ["UNREAD"], operationID: "4b8c5c4e-7a51-4d6b-9a25-3b1f3d5f2a10" } });
  assert.equal(operation.status, 200, operation.text);
  await t.drain(t.settled, 20);
  const changes = (await t.all(t.mac, mac.cursor)).entries;
  assert.deepEqual(changes.map((e) => e.id), ["m1"]);
  assert.deepEqual(changes[0].labels, ["INBOX"]);
  assert.equal(changes[0].history, String(t.gmail.messages.get("m1").hist));
  t.s.advance(11_000);
  await t.feed(t.mac, { fresh: true });
  await t.drain(t.settled, 20);
  assert.deepEqual((await t.all(t.mac, (await t.all(t.mac, mac.cursor)).cursor)).entries, []);
});

test("content is stored sealed on the first read, served from the store after, with current labels", async () => {
  const t = await mailbox({ count: 3, labels: () => ["Label_1"] });
  await t.feed(t.phone);
  await t.drain(t.settled);
  assert.equal(t.gmail.reads("message", "m2", "full"), 0);
  const first = await t.read(t.phone, "m2");
  assert.equal(first.status, 200);
  assert.equal(t.gmail.reads("message", "m2", "full"), 1);
  const keys = await t.s.deps.blobs.list(`mail/${await sha256Hex("sub-noor")}/`, 100);
  assert.equal(keys.length, 1);
  const stored = new Uint8Array(await new Response((await t.s.deps.blobs.get(keys[0])).body).arrayBuffer());
  assert.equal(Buffer.from(stored).includes("Subject m2"), false, "content is sealed at rest");
  t.gmail.modify("m2", ["STARRED"], []);
  t.s.advance(11_000);
  await t.feed(t.mac, { fresh: true });
  const second = await t.read(t.mac, "m2");
  assert.equal(t.gmail.reads("message", "m2", "full"), 1);
  assert.deepEqual(second.json.labelIds, ["Label_1", "STARRED"]);
  assert.equal(second.json.historyId, String(t.gmail.messages.get("m2").hist));
  assert.equal(second.json.payload.headers[0].value, "Subject m2");
  const attachment = { resource: "attachment", id: "m2", attachmentID: "att-1", query: [] };
  for (const who of [t.phone, t.mac]) assert.equal((await t.s.call("POST", "/v1/mail/read", { session: who.session, body: { email: EMAIL, ...attachment } })).json.data, "YWJj");
  assert.equal(t.gmail.reads("attachment", "m2"), 1);
  const minimal = t.gmail.reads("message", "m2", "minimal");
  await t.read(t.mac, "m2", "minimal");
  assert.equal(t.gmail.reads("message", "m2", "minimal"), minimal + 1);
  t.gmail.remove("m2");
  t.s.advance(11_000);
  await t.feed(t.mac, { fresh: true });
  assert.equal((await t.read(t.phone, "m2")).status, 404);
  assert.equal((await t.s.deps.blobs.list(`mail/${await sha256Hex("sub-noor")}/`, 100)).length, 0);
});

test("a content read that Google's token endpoint or Gmail drops answers later (429), never 502", async () => {
  const t = await mailbox({ count: 3, labels: () => ["Label_1"] });
  await t.feed(t.phone);
  await t.drain(t.settled);
  const refresh = t.s.google.refresh;
  t.s.google.refresh = async () => { throw new Error("token endpoint unreachable"); };
  t.s.advance(3_600_000);
  const offline = await t.read(t.phone, "m2");
  assert.equal(offline.status, 429, offline.text);
  t.s.google.refresh = refresh;
  const mailRead = t.s.google.mailRead;
  t.s.google.mailRead = async () => { throw new TypeError("Network connection lost."); };
  const dropped = await t.read(t.phone, "m2");
  assert.equal(dropped.status, 429, dropped.text);
  t.s.google.mailRead = mailRead;
  const ok = await t.read(t.phone, "m2");
  assert.equal(ok.status, 200);
  assert.equal(ok.json.id, "m2");
});

test("a device's catch-up check publishes what Gmail still has and what it deleted", async () => {
  const t = await mailbox({ count: 2 });
  await t.feed(t.phone);
  await t.drain(t.settled);
  const { cursor } = await t.all(t.phone);
  t.gmail.messages.set("old", { id: "old", threadId: "t-old", labels: new Set(["Label_1"]), internalDate: 1, hist: 900 });
  const answer = await t.s.call("POST", "/v1/mail/check", { session: t.mac.session, body: { email: EMAIL, ids: ["m1", "old", "gone-long-ago"] } });
  assert.deepEqual(answer.json, { read: 2 });
  await t.drain(t.settled, 20);
  const entries = t.latest((await t.all(t.mac, cursor)).entries);
  assert.deepEqual(entries.get("old").labels, ["Label_1"]);
  assert.equal(entries.get("gone-long-ago").deleted, true);
  assert.ok(entries.has("m1"));
});

test("unlinking Google or deleting the account wipes the mailbox and its stored content", async () => {
  for (const how of ["unlink", "delete-account", "eligibility"]) {
    const t = await mailbox({ count: 3 });
    await t.feed(t.phone);
    await t.drain(t.settled);
    await t.read(t.phone, "m3");
    const prefix = `mail/${await sha256Hex("sub-noor")}/`;
    assert.ok((await t.s.deps.blobs.list(prefix, 100)).length > 0);
    if (how === "unlink") assert.equal((await t.s.call("DELETE", "/v1/google", { session: t.phone.session, body: { email: EMAIL } })).status, 204);
    if (how === "delete-account") {
      t.s.google.person("delete-code", "sub-noor", EMAIL);
      assert.equal((await t.s.call("DELETE", "/v1/account", { session: t.phone.session, body: { code: "delete-code" } })).status, 204);
    }
    if (how === "eligibility") {
      await t.s.db.run("UPDATE feature_access SET expires_at=? WHERE feature='email'", t.s.now() - 1);
      t.s.advance(11_000);
      await t.s.mailboxes.get("sub-noor").arm();
      await t.s.mailboxes.due();
    }
    assert.deepEqual(await t.s.deps.blobs.list(prefix, 100), [], how);
    assert.equal(await t.status(), null, how);
    assert.equal(await t.s.count("mail_mailboxes"), 0, how);
    if (how !== "delete-account") assert.notEqual((await t.feed(t.phone)).status, 200, how);
  }
});

test("every Google read the mailbox makes is paced, and backfill never queues ahead of a person", async () => {
  const t = await mailbox({ count: 20 });
  await t.feed(t.phone);
  await t.drain(t.settled);
  const pacing = async () => Number((await t.s.db.first("SELECT next_at FROM mail_read_pacing WHERE google_sub='sub-noor'")).next_at);
  t.gmail.add("new-1", ["Label_1"]);
  t.s.advance(11_000);
  await t.feed(t.mac, { fresh: true });
  await t.drain(t.settled, 20);
  const before = await pacing();
  await t.s.db.run("UPDATE mail_read_pacing SET next_at=? WHERE google_sub='sub-noor'", t.s.now() + 5_000);
  t.gmail.oldest = Number.MAX_SAFE_INTEGER;
  t.s.advance(11_000);
  await t.s.mailboxes.get("sub-noor").poke();
  await t.drain(async () => (await t.status()).scanning === "listing", 50);
  await t.s.db.run("UPDATE mail_read_pacing SET next_at=? WHERE google_sub='sub-noor'", t.s.now() + 5_000);
  const start = t.s.now(), calls = t.gmail.calls.length;
  await t.s.mailboxes.due();
  assert.ok(t.s.mailboxes.wakes()["sub-noor"] >= start + 5_000, "the step waits for the slot instead of reading");
  assert.ok(t.gmail.calls.slice(calls).every((c) => c.resource !== "messages"), "no listing taken from a busy queue");
  assert.ok(before > 0);
  t.gmail.oldest = 0;
  await t.drain(t.settled);
  assert.ok(await pacing() > before);
});

test("the feed answers only an eligible account's own Mail link, and refuses what it cannot parse", async () => {
  const t = await mailbox({ count: 1 });
  for (const body of [{}, { email: EMAIL, after: "x" }, { email: EMAIL, limit: 0 }, { email: EMAIL, limit: 5000 }, { email: EMAIL, after: 5 }])
    assert.equal((await t.s.call("POST", "/v1/mail/feed", { session: t.phone.session, body })).status, 400, JSON.stringify(body));
  assert.equal((await t.s.call("POST", "/v1/mail/feed", { body: { email: EMAIL } })).status, 401);
  assert.equal((await t.s.call("POST", "/v1/mail/feed", { session: t.phone.session, body: { email: "someone@plan.example" } })).status, 403);
  assert.equal((await t.s.call("POST", "/v1/mail/check", { session: t.phone.session, body: { email: EMAIL, ids: ["m1"] } })).status, 409);
  await t.s.db.run("UPDATE feature_access SET expires_at=? WHERE feature='email'", t.s.now() - 1);
  assert.equal((await t.feed(t.phone)).status, 403);
  assert.equal(t.gmail.calls.length, 0);
});

test("a device asks for the head before it walks the feed, and the walk is unchanged by it", async () => {
  const t = await mailbox({ count: 9 });
  const ask = (body) => t.s.call("POST", "/v1/mail/feed", { session: t.phone.session, body: { email: EMAIL, ...body } });
  for (const body of [{ head: false }, { head: "yes" }, { head: true, after: "3" }])
    assert.equal((await ask(body)).status, 400, JSON.stringify(body));
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  const head = (await ask({ head: true, limit: 4 })).json;
  assert.equal(head.head, true);
  assert.equal(head.entries.length, 4);
  assert.ok(head.entries.every((e) => e.labels.includes("INBOX")));
  const walked = await t.all(t.phone);
  assert.equal(walked.entries.length, 9);
  assert.equal((await ask({ head: true })).json.entries.length, walked.entries.filter((e) => e.labels.includes("INBOX")).length);
});

test("the head is the current Inbox newest first, read through its own index, and leaves the feed cursor alone", () => {
  const port = sqlitePort(new DatabaseSync(":memory:"));
  box.ensure(port, { sub: "sub", email: EMAIL, account: "acc", epoch: "e", now: 1 });
  box.begin(port, { historyId: 100, labels: ["INBOX", "UNREAD"], now: 1 });
  const day = 86_400_000;
  box.applyRead(port, { id: "old", threadId: "t1", labelIds: ["INBOX"], historyId: "110", internalDate: String(1 * day) }, { now: 2 });
  box.applyRead(port, { id: "archived", threadId: "t2", labelIds: ["Label_1"], historyId: "111", internalDate: String(5 * day) }, { now: 2 });
  box.applyRead(port, { id: "new", threadId: "t3", labelIds: ["INBOX", "UNREAD"], historyId: "112", internalDate: String(9 * day) }, { now: 2 });
  box.applyRead(port, { id: "gone", threadId: "t4", labelIds: ["INBOX"], historyId: "113", internalDate: String(7 * day) }, { now: 2 });
  box.applyGone(port, "gone", { now: 3 });
  const answer = box.head(port, { limit: 10 });
  assert.deepEqual(answer.entries.map((e) => e.id), ["new", "old"]);
  assert.deepEqual([answer.head, answer.more, answer.cursor, answer.epoch], [true, false, "0", "e"]);
  assert.deepEqual(box.head(port, { limit: 1 }).entries.map((e) => e.id), ["new"]);
  assert.equal(box.feed(port, { after: null, limit: 10 }).entries.length, 4);
  const plan = port.exec(`EXPLAIN QUERY PLAN ${box.INBOX_HEAD}`, 10).map((r) => r.detail).join("\n");
  assert.match(plan, /msg_inbox/);
  assert.doesNotMatch(plan, /TEMP B-TREE/);
});

test("listings add and never remove; a read older than what is stored changes nothing", () => {
  const port = sqlitePort(new DatabaseSync(":memory:"));
  box.ensure(port, { sub: "sub", email: EMAIL, account: "acc", epoch: "e", now: 1 });
  const scan = box.begin(port, { historyId: 100, labels: ["INBOX", "UNREAD"], now: 1 });
  box.applyListing(port, { label: "INBOX", ids: [{ id: "a", threadId: "t" }], floor: scan.floor, now: 1 });
  box.applyListing(port, { label: "", ids: [{ id: "a", threadId: "t" }], floor: scan.floor, now: 1 });
  for (let s = box.scanState(port); s; s = box.scanState(port)) {
    if (s.phase === "listing") box.setMeta(port, "scan", JSON.stringify({ ...s, phase: "closing", after: 0 }));
    else box.closeBatch(port, { scan: s, now: 1 });
  }
  assert.deepEqual(box.feed(port, { after: null, limit: 10 }).entries.map((e) => e.labels), [["INBOX"]]);
  box.applyRead(port, { id: "a", threadId: "t", labelIds: ["INBOX", "STARRED"], historyId: "150" }, { now: 2 });
  box.applyRead(port, { id: "a", threadId: "t", labelIds: [], historyId: "120" }, { now: 3 });
  const [entry] = box.feed(port, { after: null, limit: 10 }).entries;
  assert.deepEqual(entry.labels, ["INBOX", "STARRED"]);
  assert.equal(entry.history, "150");
  box.applyListing(port, { label: "UNREAD", ids: [], floor: 160, now: 4, mark: false });
  assert.deepEqual(box.feed(port, { after: null, limit: 10 }).entries[0].labels, ["INBOX", "STARRED"]);
  box.applyGone(port, "a", { now: 5 });
  assert.equal(box.applyRead(port, { id: "a", threadId: "t", labelIds: ["INBOX"], historyId: "200" }, { now: 6 }).gone, true);
  assert.equal(box.feed(port, { after: null, limit: 10 }).entries[0].deleted, true);
});

const fullReads = (gmail, from = 0) => gmail.calls.slice(from).filter((c) => c.resource === "message" && c.format === "full").map((c) => c.id);
async function fillDone(t) { await t.drain(async () => (await t.status()).fill.done !== null, 2000); }

test("the fill stores every message's content newest first after the scan, and skips Spam and Trash", async () => {
  const t = await mailbox({ count: 40, labels: (i) => (i === 7 ? ["SPAM"] : i === 8 ? ["TRASH"] : i % 4 ? ["Label_1"] : ["INBOX"]) });
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  const from = t.gmail.calls.length;
  await fillDone(t);
  const filled = fullReads(t.gmail, from);
  const expected = Array.from({ length: 40 }, (_, i) => `m${40 - i}`).filter((id) => !["m7", "m8"].includes(id) && Number(id.slice(1)) % 4 !== 0);
  assert.deepEqual(filled, expected, "newest first, each once, the Inbox head already there");
  const st = await t.status();
  assert.equal(st.counts.cached, 38);
  const entries = t.latest((await t.all(t.mac)).entries);
  for (const [id, e] of entries) assert.equal(e.content === true, !["m7", "m8"].includes(id), id);
});

test("the fill stops at its window and resumes from its watermark after a restart", async () => {
  const t = await mailbox({ count: 60, labels: () => ["Label_1"], config: { mailFillDays: 30 } });
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  let from = t.gmail.calls.length;
  for (let i = 0; i < 6; i++) { await t.s.mailboxes.due(); t.s.advance(2000); }
  const before = fullReads(t.gmail, from);
  assert.ok(before.length >= 3 && before.length < 20, String(before.length));
  const mark = (await t.status()).fill.after;
  assert.equal(mark, before.at(-1));
  t.s.mailboxes.close();
  assert.equal((await t.feed(t.phone)).status, 200);
  from = t.gmail.calls.length;
  await fillDone(t);
  const after = fullReads(t.gmail, from);
  assert.equal(new Set([...before, ...after]).size, before.length + after.length, "nothing read twice");
  assert.equal(after[0], `m${Number(mark.slice(1)) - 1}`, "the walk goes on below the watermark");
  assert.equal(before.length + after.length, 20, "twenty in a row older than the window end it");
  const done = (await t.status()).fill;
  assert.ok(done.done !== null);
  const quiet = t.gmail.calls.length;
  t.s.advance(60 * 60 * 1000);
  await t.s.mailboxes.due();
  assert.equal(fullReads(t.gmail, quiet).length, 0);
});

test("the fill takes only free background slots, at the ceiling less the reserve, and a person's read goes first", async () => {
  const t = await mailbox({ count: 20, labels: () => ["Label_1"] });
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  const times = [];
  const real = t.gmail.mailRead;
  t.s.google.mailRead = async (token, request) => {
    if (request.resource === "message") times.push({ at: t.s.now(), id: request.id });
    return real(token, request);
  };
  const reserved = t.s.now() + 5000;
  await t.s.db.run("UPDATE mail_read_pacing SET next_at = ? WHERE google_sub = 'sub-noor'", reserved);
  await t.s.mailboxes.due();
  await fillDone(t);
  assert.ok(times[0].at >= reserved, "no fill read while a person's slot is reserved");
  assert.equal(times.length, 20);
  for (let i = 1; i < times.length; i++) assert.ok(times[i].at - times[i - 1].at >= 729, `read ${i} ${times[i].at - times[i - 1].at} ms after the last`);
  const answer = await t.read(t.phone, "m3");
  assert.equal(answer.status, 200);
});

test("a walk finished under a narrower window starts again at once when the window grows", async () => {
  const t = await mailbox({ count: 30, labels: () => ["Label_1"], config: { mailFillDays: 30 } });
  t.s.advance(400 * DAY);
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  await fillDone(t);
  assert.ok((await t.status()).fill.done !== null);
  assert.ok((await t.status()).counts.cached < 30, "the capped walk stopped short");
  const from = t.gmail.calls.length;
  delete t.s.deps.config.mailFillDays;
  t.s.advance(60 * 1000);
  await t.feed(t.phone, { fresh: true });
  await fillDone(t);
  const before = (await t.status()).counts.cached;
  assert.ok(fullReads(t.gmail, from).length > 0, "the walk starts again now");
  assert.equal(before, 30, "and takes every message");
});

test("by default the fill takes every message, however old", async () => {
  const t = await mailbox({ count: 30, labels: () => ["Label_1"] });
  t.s.advance(400 * DAY);
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  const from = t.gmail.calls.length;
  await fillDone(t);
  assert.equal(new Set(fullReads(t.gmail, from)).size, 30);
  const entries = t.latest((await t.all(t.mac)).entries);
  for (const [id, e] of entries) assert.equal(e.content, true, id);
});

test("with no cap, old content is kept however long it goes unread", () => {
  const db = new DatabaseSync(":memory:");
  const port = sqlitePort(db);
  box.migrate(port);
  const now = Date.UTC(2026, 9, 15);
  port.exec("INSERT INTO msg (id, thread, known, date, cached, used_at, labels) VALUES ('old', 't', 1, ?, 100, ?, '[]')", now - 3000 * DAY, now - 500 * DAY);
  assert.deepEqual(box.maintain(port, { now, keepSince: 0 }), []);
});

test("content the fill keeps inside its window is not dropped as unused", () => {
  const db = new DatabaseSync(":memory:");
  const port = sqlitePort(db);
  box.migrate(port);
  const now = Date.UTC(2026, 9, 15);
  for (const [id, date] of [["new", now - 10 * DAY], ["old", now - 300 * DAY]]) {
    port.exec("INSERT INTO msg (id, thread, known, date, cached, used_at, labels) VALUES (?, 't', 1, ?, 100, ?, '[]')", id, date, now - 120 * DAY);
  }
  const dropped = box.maintain(port, { now, keepSince: now - 183 * DAY });
  assert.deepEqual(dropped, ["old"]);
});

async function textDone(t) {
  await t.drain(async () => { const st = await t.status(); return st.fill.done !== null && st.counts.textTodo === 0; }, 2000);
}

test("attachment text is read once, sealed, published again and handed to the devices with the message", async () => {
  const t = await mailbox({ count: 4, labels: () => ["INBOX"] });
  const converted = [];
  t.s.deps.ai = { async toMarkdown(doc) {
    if (!doc.blob.type) throw Object.assign(new Error("Too small: expected string to have >=1 characters"), { name: "AiInternalError" });
    converted.push(doc.name);
    return { name: doc.name, format: "markdown", data: `# ${doc.name}\n\n${await doc.blob.text()}` };
  } };
  t.gmail.messages.get("m2").attachments = [
    { filename: "Lease Final.pdf", text: "monthly rent 2400 dollars" },
    { filename: "photo.png", text: "not read" },
    { filename: "invite.ics", text: "BEGIN:VCALENDAR SUMMARY:Board meeting", inline: true },
  ];
  t.gmail.messages.get("m3").attachments = [{ filename: "huge.pdf", text: "x", size: 20 * 1024 * 1024 }];
  assert.equal((await t.feed(t.phone)).status, 200);
  await textDone(t);
  assert.deepEqual(converted, ["Lease Final.pdf"], "a PDF is converted; images, text files and oversize files are not");
  assert.equal(t.gmail.reads("attachment"), 1, "one read: the inline calendar file needs none");
  const st = await t.status();
  assert.equal(st.counts.textStored, 1);
  const entries = t.latest((await t.all(t.mac)).entries);
  assert.equal(entries.get("m2").text, true);
  for (const id of ["m1", "m3", "m4"]) assert.equal(entries.get(id).text, undefined, id);
  const pull = await t.s.call("POST", "/v1/mail/content", { session: t.mac.session, body: { email: EMAIL, ids: ["m2", "m3"] } });
  assert.equal(pull.status, 200, pull.text);
  const byID = Object.fromEntries(pull.json.messages.map((m) => [m.id, m]));
  assert.deepEqual(byID.m2.attachmentText.map((a) => a.name), ["Lease Final.pdf", "invite.ics"]);
  assert.match(byID.m2.attachmentText[0].text, /monthly rent 2400/);
  assert.match(byID.m2.attachmentText[1].text, /Board meeting/);
  assert.equal(byID.m3.attachmentText, undefined);
  const key = `mail/${await sha256Hex("sub-noor")}/${await sha256Hex("m2")}/a-${await sha256Hex("banana-attachment-text-v1")}`;
  const object = await t.s.deps.blobs.get(key);
  assert.ok(object);
  assert.ok(!new TextDecoder().decode(new Uint8Array(await new Response(object.body).arrayBuffer())).includes("monthly rent"));
  const reads = t.gmail.reads("attachment");
  t.s.advance(7 * 60 * 60 * 1000);
  await textDone(t);
  assert.equal(t.gmail.reads("attachment"), reads);
  assert.deepEqual(converted, ["Lease Final.pdf"]);
});

test("without Workers AI only text attachments are read, and a refused file costs nothing else", async () => {
  const t = await mailbox({ count: 3, labels: () => ["INBOX"] });
  t.gmail.messages.get("m1").attachments = [{ filename: "notes.txt", text: "gate code 4417" }, { filename: "plan.pdf", text: "pdf words" }];
  assert.equal((await t.feed(t.phone)).status, 200);
  await textDone(t);
  let pull = await t.s.call("POST", "/v1/mail/content", { session: t.mac.session, body: { email: EMAIL, ids: ["m1"] } });
  assert.deepEqual(pull.json.messages[0].attachmentText.map((a) => a.name), ["notes.txt"]);
  let calls = 0;
  t.s.deps.ai = { async toMarkdown() { calls++; throw new Error("conversion failed"); } };
  t.gmail.add("m9", ["INBOX", "UNREAD"]);
  t.gmail.messages.get("m9").attachments = [{ filename: "broken.docx", text: "?" }, { filename: "list.csv", text: "eggs,milk" }];
  t.s.advance(11_000);
  await t.feed(t.phone, { fresh: true });
  await textDone(t);
  assert.equal(calls, 1);
  pull = await t.s.call("POST", "/v1/mail/content", { session: t.mac.session, body: { email: EMAIL, ids: ["m9"] } });
  assert.deepEqual(pull.json.messages[0].attachmentText.map((a) => a.name), ["list.csv"]);
});

test("content stored before attachment text existed is queued to be looked at once", () => {
  const db = new DatabaseSync(":memory:");
  const port = sqlitePort(db);
  box.migrate(port);
  port.exec("DELETE FROM meta WHERE key = 'text_backfilled'");
  for (const [id, cached] of [["a1", 100], ["a2", 0], ["a10", 50]]) port.exec("INSERT INTO msg (id, thread, known, cached, labels) VALUES (?, 't', 1, ?, '[]')", id, cached);
  box.migrate(port);
  assert.deepEqual(box.textNext(port), { id: "a10", parts: null, tries: 0 }, "newest first, parts unknown");
  box.textDone(port, "a10", 2);
  assert.equal(box.textNext(port).id, "a1");
  box.textDone(port, "a1", 2);
  assert.equal(box.textNext(port), null);
  box.migrate(port);
  assert.equal(box.textNext(port), null, "only once");
});

test("a device pulls many messages' content at once, from the store only, and only its own", async () => {
  const t = await mailbox({ count: 6, labels: () => ["INBOX"] });
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  t.gmail.add("m7", ["Label_1"]);
  t.s.advance(11_000);
  await t.feed(t.phone, { fresh: true });
  await t.s.db.run("UPDATE mail_read_pacing SET next_at = ? WHERE google_sub = 'sub-noor'", t.s.now() + 60_000);
  const reads = t.gmail.calls.length;
  const pull = await t.s.call("POST", "/v1/mail/content", { session: t.mac.session, body: { email: EMAIL, ids: ["m6", "m2", "m7", "nope"] } });
  assert.equal(pull.status, 200, pull.text);
  assert.equal(t.gmail.calls.length, reads, "a pull asks Google nothing");
  const byID = Object.fromEntries(pull.json.messages.map((m) => [m.id, m]));
  assert.equal(byID.m6.message.id, "m6");
  assert.deepEqual(byID.m6.message.labelIds, ["INBOX"]);
  assert.ok(byID.m6.message.payload, "the full message");
  assert.equal(byID.m7.missing, true);
  assert.equal(byID.nope.missing, true);
  const keyOf = async (id) => `mail/${await sha256Hex("sub-noor")}/${await sha256Hex(id)}/m`;
  const sealed = await t.s.deps.blobs.get(await keyOf("m6"));
  const bytes = new Uint8Array(await new Response(sealed.body).arrayBuffer());
  assert.ok(!new TextDecoder().decode(bytes).includes("Subject m6"));
  const sha = Buffer.from(await crypto.subtle.digest("SHA-256", bytes)).toString("hex");
  assert.ok(await t.s.deps.blobs.put(await keyOf("m2"), new Blob([bytes]).stream(), { sha256: sha }));
  const swapped = await t.s.call("POST", "/v1/mail/content", { session: t.mac.session, body: { email: EMAIL, ids: ["m2"] } });
  assert.equal(swapped.json.messages[0].missing, true, "m6's object does not open as m2");
  t.s.google.person("other", "sub-other", "other@plan.example");
  const other = (await t.s.signIn("other", device("device-other"))).json;
  const refused = await t.s.call("POST", "/v1/mail/content", { session: other.session, body: { email: EMAIL, ids: ["m6"] } });
  assert.equal(refused.status, 403);
  assert.equal((await t.s.call("POST", "/v1/mail/content", { body: { email: EMAIL, ids: ["m6"] } })).status, 401);
  assert.equal((await t.s.call("POST", "/v1/mail/content", { session: t.mac.session, body: { email: EMAIL, ids: Array.from({ length: 51 }, (_, i) => `x${i}`) } })).status, 400);
});

async function pushSigner() {
  const pair = await crypto.subtle.generateKey({ name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" }, true, ["sign", "verify"]);
  const jwk = { ...(await crypto.subtle.exportKey("jwk", pair.publicKey)), kid: "k1", alg: "RS256", use: "sig" };
  const b64 = (bytes) => Buffer.from(bytes).toString("base64url");
  const sign = async (claims, header = { alg: "RS256", kid: "k1", typ: "JWT" }) => {
    const input = `${b64(Buffer.from(JSON.stringify(header)))}.${b64(Buffer.from(JSON.stringify(claims)))}`;
    return `${input}.${b64(new Uint8Array(await crypto.subtle.sign("RSASSA-PKCS1-v1_5", pair.privateKey, new TextEncoder().encode(input))))}`;
  };
  return { jwk, sign };
}

test("a Pub/Sub push token is accepted only from Google, for our audience and service account, in date", async () => {
  const { createGoogle } = await import("../src/google.js");
  const { GoogleRefused } = await import("../src/google.js");
  const signer = await pushSigner();
  const now = Date.UTC(2026, 9, 15);
  const google = createGoogle({}, async () => new Response(JSON.stringify({ keys: [signer.jwk] }), { headers: { "cache-control": "max-age=3600" } }), () => now);
  const audience = "https://service.test/v1/mail/push", serviceAccount = "push@project.iam.gserviceaccount.com";
  const good = { iss: "https://accounts.google.com", aud: audience, email: serviceAccount, email_verified: true, iat: now / 1000 - 10, exp: now / 1000 + 3600 };
  assert.deepEqual(await google.verifyPushToken(await signer.sign(good), { audience, serviceAccount }), { email: serviceAccount });
  for (const [why, claims] of [
    ["audience", { ...good, aud: "https://elsewhere.test/v1/mail/push" }],
    ["issuer", { ...good, iss: "https://evil.test" }],
    ["expired", { ...good, exp: now / 1000 - 120 }],
    ["future", { ...good, iat: now / 1000 + 600 }],
    ["service account", { ...good, email: "someone@project.iam.gserviceaccount.com" }],
    ["unverified", { ...good, email_verified: false }],
  ]) await assert.rejects(google.verifyPushToken(await signer.sign(claims), { audience, serviceAccount }), GoogleRefused, why);
  const forged = (await signer.sign(good)).split(".");
  forged[1] = Buffer.from(JSON.stringify({ ...good, aud: audience, email: serviceAccount, exp: now / 1000 + 99999 })).toString("base64url");
  await assert.rejects(google.verifyPushToken(forged.join("."), { audience, serviceAccount }), GoogleRefused, "signature");
  await assert.rejects(google.verifyPushToken(await signer.sign(good, { alg: "none", kid: "k1" }), { audience, serviceAccount }), GoogleRefused, "alg");
});

const PUSH_CONFIG = { mailPushTopic: "projects/PROJECT/topics/gmail", mailPushServiceAccount: "push@project.iam.gserviceaccount.com" };
const notice = (email, historyId = "1") => ({ message: { data: Buffer.from(JSON.stringify({ emailAddress: email, historyId })).toString("base64"), messageId: "1" }, subscription: "projects/PROJECT/subscriptions/gmail" });

async function pushed(options = {}) {
  const t = await mailbox({ ...options, config: { ...PUSH_CONFIG, ...(options.config ?? {}) }, push: true });
  const g = t.s.google;
  g.mailWatches = []; g.mailStops = [];
  g.mailWatch = async (token, body) => { g.mailWatches.push({ token, ...body }); return { historyId: String(t.gmail.historyId), expiration: String(t.s.now() + 7 * DAY) }; };
  g.mailStopWatch = async (token) => { g.mailStops.push(token); };
  g.verifyPushToken = async (jwt, expected) => {
    if (jwt !== "token-good-0123456789abcdef") { const { GoogleRefused } = await import("../src/google.js"); throw new GoogleRefused("push token signature"); }
    assert.equal(expected.audience, "https://service.test/v1/mail/push");
    assert.equal(expected.serviceAccount, PUSH_CONFIG.mailPushServiceAccount);
    return { email: expected.serviceAccount };
  };
  const post = (body, token = "token-good-0123456789abcdef") => t.s.call("POST", "/v1/mail/push", { body, headers: token ? { authorization: `Bearer ${token}` } : {} });
  return { ...t, post };
}

test("Gmail's push wakes the right mailbox, which reads history, stores the new mail, and pushes the devices once", async () => {
  const t = await pushed({ count: 3, labels: () => ["INBOX"] });
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  assert.equal(t.s.google.mailWatches.length, 1, "the mailbox started its watch");
  assert.equal(t.s.google.mailWatches[0].topicName, PUSH_CONFIG.mailPushTopic);
  assert.ok((await t.status()).watchExpires > t.s.now() + 6 * DAY, "recorded");
  const stable = device("device-stable", { platform: "ipad", push: pushToken(3), capabilities: [] });
  t.s.google.person("noor-stable", "sub-noor", EMAIL, "noor-stable", { scopes: "https://www.googleapis.com/auth/gmail.modify" });
  assert.equal((await t.s.signIn("noor-stable", stable, t.phone.session)).status, 200);
  t.s.apns.sends.length = 0;
  for (const id of ["n1", "n2", "n3"]) t.gmail.add(id, ["INBOX", "UNREAD"]);
  t.s.advance(1000);
  for (let i = 0; i < 3; i++) assert.equal((await t.post(notice(EMAIL, "99999999"))).status, 204);
  await t.s.mailboxes.due();
  for (const id of ["n1", "n2", "n3"]) assert.equal(t.gmail.reads("message", id, "full"), 1, id);
  const mailPushes = t.s.apns.sends.filter((p) => p.collapseId === "mail");
  assert.equal(mailPushes.length, 2, "one push to each of the two devices with Mail");
  assert.ok(!mailPushes.some((p) => p.token === stable.push), "none to the device without Mail");
  assert.deepEqual(mailPushes[0].payload, { aps: { "content-available": 1 }, b: { k: "mail" } });
  assert.ok(!JSON.stringify(mailPushes[0].payload).includes("@"), "no address in a push");
  t.gmail.add("n4", ["INBOX"]);
  await t.post(notice(EMAIL));
  await t.s.mailboxes.due();
  assert.equal(t.s.apns.sends.filter((p) => p.collapseId === "mail").length, 2, "not yet");
  t.s.advance(180_000);
  await t.s.mailboxes.due();
  assert.equal(t.s.apns.sends.filter((p) => p.collapseId === "mail").length, 4);
  const entries = t.latest((await t.all(t.phone)).entries);
  for (const id of ["n1", "n2", "n3", "n4"]) assert.equal(entries.get(id).content, true, id);
});

test("the push endpoint refuses a bad token and ignores what it cannot place", async () => {
  const t = await pushed({ count: 1 });
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  const polls = t.gmail.reads("history");
  assert.equal((await t.post(notice(EMAIL), null)).status, 401);
  assert.equal((await t.post(notice(EMAIL), "token-bad-0123456789abcdef")).status, 401);
  assert.equal((await t.post(notice("stranger@plan.example"))).status, 204);
  assert.equal((await t.post({ message: { data: "not base64 json" } })).status, 204);
  await t.s.mailboxes.due();
  assert.equal(t.gmail.reads("history"), polls, "nothing woke");
  const plain = await mailbox({ count: 1 });
  assert.equal((await plain.s.call("POST", "/v1/mail/push", { body: notice(EMAIL), headers: { authorization: "Bearer token-good-0123456789abcdef" } })).status, 404);
});

test("with a live watch the idle poll is stretched; without one it is not", async () => {
  const run = async (config) => {
    const t = config ? await pushed({ count: 1 }) : await mailbox({ count: 1 });
    assert.equal((await t.feed(t.phone)).status, 200);
    await t.drain(t.settled);
    t.s.advance(2 * DAY);
    await t.s.mailboxes.due();
    const before = t.gmail.reads("history");
    t.s.advance(60 * 60 * 1000);
    await t.s.mailboxes.due();
    return t.gmail.reads("history") - before;
  };
  assert.ok((await run(false)) >= 1, "polled within the hour");
  assert.equal(await run(true), 0, "a watched mailbox waits for the push (and polls every two hours)");
});

test("the quarter-hour job renews a watch a day before it ends, and disconnecting Google stops it", async () => {
  const { runJob } = await import("../src/job.js");
  const t = await pushed({ count: 1 });
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  assert.equal(t.s.google.mailWatches.length, 1);
  assert.equal((await runJob(t.s.deps)).mailWatches, undefined, "nothing due");
  t.s.advance(6 * DAY + 60_000);
  const result = await runJob(t.s.deps);
  assert.deepEqual(result.mailWatches, { due: 1, renewed: 1 });
  assert.equal(t.s.google.mailWatches.length, 2);
  const row = await t.s.db.first("SELECT watch_expires_at FROM mail_mailboxes WHERE google_sub = 'sub-noor'");
  assert.equal(Number(row.watch_expires_at), t.s.now() + 7 * DAY);
  assert.equal((await t.s.call("DELETE", "/v1/google", { session: t.phone.session, body: { email: EMAIL } })).status, 204);
  assert.equal(t.s.google.mailStops.length, 1, "stopped while the grant still worked");
  assert.equal(await t.s.count("mail_mailboxes"), 0);
});


function recordReads(t) {
  const reads = [], waits = [];
  const real = t.gmail.mailRead;
  t.s.google.mailRead = async (token, request) => {
    if (request.resource === "message" && (request.query.find((q) => q.name === "format")?.value ?? "full") === "full") reads.push(t.s.now());
    return t.answer ? t.answer(token, request, real) : real(token, request);
  };
  const sleep = t.s.deps.sleep;
  t.s.deps.sleep = async (ms) => { waits.push(ms); return sleep(ms); };
  return { reads, waits };
}

test("in a quiet minute the fill reads at the ceiling less the reserve: 4,940 units, 82 full reads", async () => {
  const t = await mailbox({ count: 200, labels: () => ["Label_1"] });
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  const { reads } = recordReads(t);
  const start = t.s.now();
  await t.drain(async () => t.s.now() - start >= 60_000, 5000);
  const inMinute = reads.filter((at) => at - start < 60_000).length;
  assert.ok(inMinute >= 81 && inMinute <= 83, `${inMinute} full reads in a quiet minute`);
  assert.ok(inMinute * 60 <= 5000 - 60 + 60, "never above the ceiling");
});

test("a slow answer from Google doesn't slow the fill: its pace is counted from when each read starts", async () => {
  const t = await mailbox({ count: 200, labels: () => ["Label_1"] });
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  const { reads } = recordReads(t);
  t.answer = async (token, request, real) => {
    if (request.resource === "message") t.s.advance(400);
    return real(token, request);
  };
  const start = t.s.now();
  await t.drain(async () => t.s.now() - start >= 60_000, 5000);
  const inMinute = reads.filter((at) => at - start < 60_000).length;
  assert.ok(inMinute >= 81 && inMinute <= 83, `${inMinute} full reads in a minute of 400 ms answers`);
});

test("a person's read arriving during a fill burst gets a slot within one slot interval", async () => {
  const t = await mailbox({ count: 120, labels: () => ["Label_1"] });
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  const { reads, waits } = recordReads(t);
  const start = t.s.now();
  await t.drain(async () => reads.length >= 10, 2000);
  t.gmail.add("fresh", ["Label_1"]);
  t.s.advance(11_000);
  await t.feed(t.phone, { fresh: true });
  waits.length = 0;
  const answer = await t.read(t.phone, "fresh");
  assert.equal(answer.status, 200);
  assert.ok(waits.every((ms) => ms <= 720), `waited ${waits} ms`);
  assert.ok(reads.length >= 10 && start <= t.s.now());
});

test("Google's limit halves the fill for five minutes, then it ramps back to full", async () => {
  const t = await mailbox({ count: 900, labels: () => ["Label_1"] });
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  const { reads } = recordReads(t);
  await t.drain(async () => reads.length >= 5, 2000);
  let limitOnce = true;
  t.answer = async (token, request, real) => {
    if (limitOnce && request.resource === "message") { limitOnce = false; return { status: 429, body: { error: { code: 429, errors: [{ reason: "rateLimitExceeded" }] } } }; }
    return real(token, request);
  };
  await t.drain(async () => !limitOnce, 200);
  const limitedAt = t.s.now();
  const count = (from, to) => reads.filter((at) => at >= limitedAt + from && at < limitedAt + to).length;
  await t.drain(async () => t.s.now() - limitedAt >= 11 * 60_000, 20_000);
  const halved = count(60_000, 120_000), ramping = count(7 * 60_000, 8 * 60_000), full = count(10 * 60_000, 11 * 60_000);
  assert.ok(halved >= 40 && halved <= 42, `${halved} reads a minute while backed off (41 is half)`);
  assert.ok(ramping > halved && ramping < full, `ramping: ${ramping}`);
  assert.ok(full >= 81 && full <= 83, `${full} reads a minute after the ramp`);
});

test("listings and verification go before the fill", async () => {
  const t = await mailbox({ count: 60, labels: () => ["Label_1"] });
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  const before = t.gmail.calls.length;
  await t.s.call("POST", "/v1/mail/check", { session: t.phone.session, body: { email: EMAIL, ids: ["m1", "m2", "m3", "m4", "m5"] } });
  t.gmail.oldest = Number.MAX_SAFE_INTEGER;
  t.s.advance(11_000);
  await t.feed(t.phone, { fresh: true });
  t.gmail.oldest = 0;
  await t.drain(async () => (await t.status()).fill.done !== null, 3000);
  const calls = t.gmail.calls.slice(before).map((c, i) => ({ ...c, i }));
  const firstFill = calls.find((c) => c.resource === "message" && c.format === "full")?.i ?? Infinity;
  const lastListing = Math.max(...calls.filter((c) => c.resource === "messages").map((c) => c.i));
  assert.ok(Number.isFinite(lastListing), "a scan ran");
  assert.ok(lastListing < firstFill, `every listing before the first fill read: ${calls.slice(0, 30).map((c) => c.resource + (c.format ? ":" + c.format : "")).join(" ")}`);
});

const policyOperation = (n) => `${String(n).padStart(8, '0')}-1111-1111-1111-111111111111`;
function policyRequest(t, who, sender, change = {}) {
  return t.s.call("POST", "/v1/mail/sender-policy", { session: who.session, body: { email: EMAIL, sender, ...change } });
}

test("sender blocking is shared across devices and enforces future incoming mail with Gmail readback", async () => {
  const t = await mailbox(), sender = "offers@shop.example";
  assert.equal((await policyRequest(t, t.phone, sender)).json.blocked, false);
  const block = await policyRequest(t, t.phone, sender, { blocked: true, revision: 0, operation: policyOperation(1) });
  assert.equal(block.status, 200, block.text);
  assert.equal((await policyRequest(t, t.mac, sender)).json.blocked, true);
  for (const [id, from] of [["blocked", sender], ["allowed", "other@shop.example"], ["old", sender]]) {
    t.gmail.add(id); t.gmail.messages.get(id).from = from; t.gmail.messages.get(id).internalDate = t.s.now() + (id === "old" ? -1000 : 1000);
  }
  await t.feed(t.phone);
  await t.drain(async () => t.gmail.messages.get("blocked").labels.has("SPAM") && await t.settled());
  assert.equal(t.gmail.messages.get("blocked").labels.has("INBOX"), false);
  assert.equal(t.gmail.messages.get("allowed").labels.has("INBOX"), true);
  assert.equal(t.gmail.messages.get("old").labels.has("INBOX"), true, "an old message is not newly blocked by a content read");
  assert.equal((await t.read(t.phone, "old")).status, 200);
  assert.equal(t.gmail.messages.get("old").labels.has("INBOX"), true);
  const labels = t.latest((await t.all(t.mac)).entries).get("blocked").labels;
  assert.ok(labels.includes("SPAM")); assert.ok(!labels.includes("INBOX"));
  assert.equal((await policyRequest(t, t.mac, sender, { blocked: false, revision: 1, operation: policyOperation(2) })).status, 200);
  t.gmail.add("later"); t.gmail.messages.get("later").from = sender; t.gmail.messages.get("later").internalDate = t.s.now() + 1000;
  await t.s.mailboxes.get("sub-noor").wake();
  await t.drain(async () => t.latest((await t.all(t.phone)).entries).has("later") && await t.settled());
  assert.ok(t.gmail.messages.get("later").labels.has("INBOX"));
  assert.ok(t.gmail.messages.get("blocked").labels.has("SPAM"));
  assert.equal((await policyRequest(t, t.phone, sender, { blocked: true, revision: 0, operation: policyOperation(1) })).status, 409);
});

test("an exact domain can be blocked and unblocked through the shared Mail endpoint", async () => {
  const t = await mailbox(), sender = "shop.example", scope = "domain";
  const block = await policyRequest(t, t.phone, sender, { scope, blocked: true, revision: 0, operation: policyOperation(1) });
  assert.equal(block.status, 200, block.text);
  assert.equal((await policyRequest(t, t.mac, sender, { scope })).json.blocked, true);
  assert.equal((await policyRequest(t, t.mac, "person@shop.example")).json.blocked, false);
  t.gmail.add("same-domain"); t.gmail.messages.get("same-domain").from = "person@shop.example";
  t.gmail.messages.get("same-domain").internalDate = t.s.now() + 1000;
  await t.feed(t.phone);
  await t.drain(async () => t.gmail.messages.get("same-domain").labels.has("SPAM") && await t.settled());
  assert.equal((await policyRequest(t, t.mac, sender, { scope, blocked: false, revision: 1, operation: policyOperation(2) })).status, 200);
  assert.equal((await policyRequest(t, t.phone, sender, { scope })).json.blocked, false);
});

test("a lost Gmail spam mutation response reconciles before retry without a duplicate write", async () => {
  const t = await mailbox(), sender = "offers@shop.example";
  await policyRequest(t, t.phone, sender, { blocked: true, revision: 0, operation: policyOperation(1) });
  let lose = true;
  t.s.google.mailMutation = async (...args) => {
    const answer = await t.gmail.mailMutation(...args);
    if (lose) { lose = false; throw new Error("response lost"); }
    return answer;
  };
  t.gmail.add("blocked"); t.gmail.messages.get("blocked").from = sender; t.gmail.messages.get("blocked").internalDate = t.s.now() + 1000;
  await t.feed(t.phone);
  await t.drain(async () => !lose && await t.settled());
  assert.ok(t.gmail.messages.get("blocked").labels.has("SPAM"));
  assert.equal(t.gmail.writes.filter(w => w.id === "blocked" && w.add?.includes("SPAM")).length, 1);
  assert.ok(t.latest((await t.all(t.phone)).entries).get("blocked").labels.includes("SPAM"));
});

test("sender-policy endpoint requires account access and rejects malformed and own-address rules", async () => {
  const t = await mailbox(), sender = "offers@shop.example";
  assert.equal((await t.s.call("POST", "/v1/mail/sender-policy", { body: { email: EMAIL, sender } })).status, 401);
  assert.equal((await policyRequest(t, t.phone, EMAIL)).status, 400);
  assert.equal((await policyRequest(t, t.phone, sender, { blocked: true })).status, 400);
  t.s.google.person("other", "sub-other", "other@plan.example");
  const other = (await t.s.signIn("other", device("device-other"))).json;
  assert.equal((await policyRequest(t, other, sender)).status, 403);
  await t.s.call("DELETE", "/v1/google", { session: t.phone.session, body: { email: EMAIL } });
  assert.equal((await policyRequest(t, t.phone, sender)).status, 403);
});

test("a grant without gmail.modify is not connected: no sender policies at all", async () => {
  const t = await mailbox(), sender = "offers@shop.example";
  await t.s.db.run("UPDATE google_links SET scopes=? WHERE sub=?", "https://www.googleapis.com/auth/gmail.readonly", "sub-noor");
  assert.equal((await policyRequest(t, t.phone, sender)).status, 403);
});

test("an acknowledged unblock fences an in-flight content-read spam application", async () => {
  const t = await mailbox(), sender = "offers@shop.example";
  await policyRequest(t, t.phone, sender, { blocked: true, revision: 0, operation: policyOperation(1) });
  t.gmail.add("blocked"); t.gmail.messages.get("blocked").from = sender; t.gmail.messages.get("blocked").internalDate = t.s.now() + 1000;
  let began, release;
  const started = new Promise(resolve => { began = resolve; });
  const gate = new Promise(resolve => { release = resolve; });
  t.s.google.mailMutation = async (...args) => { began(); await gate; return t.gmail.mailMutation(...args); };
  const reading = t.read(t.phone, "blocked");
  await started;
  let acknowledged = false;
  const unblocking = policyRequest(t, t.mac, sender, { blocked: false, revision: 1, operation: policyOperation(2) }).then(value => { acknowledged = true; return value; });
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(acknowledged, false, "unblock waits for already-started rule effects");
  release();
  assert.equal((await reading).status, 200);
  assert.equal((await unblocking).status, 200);
  assert.equal((await policyRequest(t, t.phone, sender)).json.blocked, false);
});

test("Not spam overrides a delivered message while its sender stays blocked for future mail", async () => {
  const t = await mailbox(), sender = "offers@shop.example";
  await policyRequest(t, t.phone, sender, { blocked: true, revision: 0, operation: policyOperation(1) });
  t.gmail.add("first"); Object.assign(t.gmail.messages.get("first"), { from: sender, internalDate: t.s.now() + 1000 });
  await t.feed(t.phone);
  await t.drain(async () => t.gmail.messages.get("first").labels.has("SPAM") && await t.settled());
  t.gmail.modify("first", ["INBOX"], ["SPAM"]);
  t.gmail.add("next"); Object.assign(t.gmail.messages.get("next"), { from: sender, internalDate: t.s.now() + 1000 });
  await t.s.mailboxes.get("sub-noor").wake();
  await t.drain(async () => t.gmail.messages.get("next").labels.has("SPAM") && await t.settled());
  assert.ok(t.gmail.messages.get("first").labels.has("INBOX"));
  assert.ok(!t.gmail.messages.get("first").labels.has("SPAM"));
  assert.equal((await policyRequest(t, t.mac, sender)).json.blocked, true);
  const feed = t.latest((await t.all(t.phone)).entries);
  assert.ok(feed.get("first").labels.includes("INBOX"));
  assert.ok(feed.get("next").labels.includes("SPAM"));
  assert.equal(t.gmail.writes.filter(w => w.id === "first" && w.add?.includes("SPAM")).length, 1);
});

test("a content pull's budget counts what is stored before reading it: one large message, the rest later", async () => {
  const t = await mailbox({ count: 3, labels: () => ["INBOX"] });
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  const blobs = t.s.deps.blobs, get = blobs.get.bind(blobs);
  let opened = 0;
  blobs.get = async (key) => {
    const o = await get(key);
    if (!o || !key.startsWith("mail/")) return o;
    const body = o.body.pipeThrough(new TransformStream({ start() { opened++; } }));
    return { body, size: 5 * 1024 * 1024 };
  };
  const pull = await t.s.call("POST", "/v1/mail/content", { session: t.mac.session, body: { email: EMAIL, ids: ["m1", "m2", "m3"] } });
  blobs.get = get;
  assert.equal(pull.status, 200);
  assert.deepEqual(pull.json.messages.map((m) => (m.message ? "message" : m.later ? "later" : "other")), ["message", "later", "later"]);
  assert.ok(opened <= 3);
  assert.equal(pull.json.messages.filter((m) => m.message).length, 1, "only one message's bytes were opened into the answer");
});

test("a content fetch that keeps failing goes behind the rest, and after three tries it is dropped", async () => {
  const { DatabaseSync } = await import("node:sqlite");
  const { sqlitePort } = await import("../src/adapters/spaces-sqlite.js");
  const port = sqlitePort(new DatabaseSync(":memory:"));
  box.migrate(port);
  for (const [id, at] of [["bad", 1], ["m2", 2], ["m3", 3]]) port.exec("INSERT INTO fetch (id, prio, at) VALUES (?, 1, ?)", id, at);
  assert.deepEqual(box.fetchNext(port, 1), ["bad"]);
  box.fetchFailed(port, "bad", 10);
  assert.deepEqual(box.fetchNext(port, 3), ["m2", "m3", "bad"], "the others come first now");
  box.fetchFailed(port, "bad", 11);
  box.fetchFailed(port, "bad", 12);
  assert.deepEqual(box.fetchNext(port, 3), ["m2", "m3"]);
});

test("fresh feed polls after 2s, honors wake, and coalesces concurrent fresh feeds", async () => {
  const t = await mailbox({ count: 2, labels: () => ["INBOX"] });
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  const { cursor } = await t.all(t.phone);
  t.gmail.modify("m1", [], ["INBOX"]);
  t.s.advance(2_000);
  let release;
  const gate = new Promise((resolve) => { release = resolve; });
  let startedResolve;
  const started = new Promise((resolve) => { startedResolve = resolve; });
  const realRead = t.s.google.mailRead;
  let heldHistory = 0;
  t.s.google.mailRead = async (token, request) => {
    if (request.resource === "history" && heldHistory++ === 0) {
      startedResolve();
      await gate;
    }
    return realRead(token, request);
  };
  const before = t.gmail.reads("history");
  const phoneCall = t.feed(t.phone, { fresh: true });
  await started;
  const macCall = t.feed(t.mac, { fresh: true });
  await new Promise((resolve) => setImmediate(resolve));
  release();
  const [phoneRes, macRes] = await Promise.all([phoneCall, macCall]);
  assert.equal(phoneRes.status, 200);
  assert.equal(macRes.status, 200);
  assert.equal(t.gmail.reads("history"), before + 1);
  const entries = t.latest((await t.all(t.phone, cursor)).entries);
  assert.deepEqual(entries.get("m1").labels, []);
  t.gmail.modify("m2", [], ["INBOX"]);
  await t.s.mailboxes.get("sub-noor").wake();
  const afterWake = await t.feed(t.phone, { after: entries.get("m1") ? (await t.all(t.phone, cursor)).cursor : cursor, fresh: true });
  assert.equal(afterWake.status, 200);
  const afterWakeEntries = t.latest(afterWake.json.entries);
  assert.deepEqual(afterWakeEntries.get("m2").labels, []);
});

test("fresh feed waits for an in-flight alarm poll and sees an external archive immediately", async () => {
  const t = await mailbox({ count: 2, labels: () => ["INBOX"] });
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  const { cursor } = await t.all(t.phone);
  t.gmail.modify("m1", [], ["INBOX"]);
  await t.s.mailboxes.get("sub-noor").wake();
  let release;
  const gate = new Promise((resolve) => { release = resolve; });
  let startedResolve;
  const started = new Promise((resolve) => { startedResolve = resolve; });
  const realRead = t.s.google.mailRead;
  let held = false;
  t.s.google.mailRead = async (token, request) => {
    if (request.resource === "history" && !held) {
      held = true;
      startedResolve();
      await gate;
    }
    return realRead(token, request);
  };
  const runTask = t.s.mailboxes.due();
  await started;
  const freshTask = t.feed(t.phone, { after: cursor, fresh: true });
  await new Promise((resolve) => setImmediate(resolve));
  release();
  await runTask;
  const answer = await freshTask;
  assert.equal(answer.status, 200);
  const changes = t.latest(answer.json.entries);
  assert.deepEqual(changes.get("m1").labels, []);
});

test("external archive delivered via Gmail push wakes Mail devices with a silent push", async () => {
  const t = await pushed({ count: 2, labels: () => ["INBOX"] });
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  t.s.apns.sends.length = 0;
  t.s.advance(181_000);
  t.gmail.modify("m1", [], ["INBOX"]);
  assert.equal((await t.post(notice(EMAIL))).status, 204);
  await t.s.mailboxes.due();
  const mailPushes = t.s.apns.sends.filter((p) => p.collapseId === "mail");
  assert.equal(mailPushes.length, 2);
  t.s.advance(60_000);
  t.gmail.modify("m2", [], ["INBOX"]);
  assert.equal((await t.post(notice(EMAIL))).status, 204);
  await t.s.mailboxes.due();
  assert.equal(t.s.apns.sends.filter((p) => p.collapseId === "mail").length, 2);
  t.s.advance(121_000);
  await t.s.mailboxes.due();
  assert.equal(t.s.apns.sends.filter((p) => p.collapseId === "mail").length, 4);
});

test("parseRFC5322Date parses delivery timestamps and rejects invalid calendar dates", async () => {
  const { parseRFC5322Date, effectiveMessageDate } = await import("../src/mail-date.js");
  assert.equal(parseRFC5322Date("Wed, 9 Dec 2026 10:32:56 -0800 (PST)"), Date.UTC(2026, 11, 9, 18, 32, 56));
  assert.equal(parseRFC5322Date("Mon, 7 Dec 2026 11:17:05 -0000"), Date.UTC(2026, 11, 7, 11, 17, 5));
  assert.equal(parseRFC5322Date("9 Dec 26 18:32 GMT"), Date.UTC(2026, 11, 9, 18, 32, 0));
  assert.equal(parseRFC5322Date("Thu, 09 Jan 2026 09:05:03 -05:00 (EST)"), Date.UTC(2026, 0, 9, 14, 5, 3));
  assert.equal(parseRFC5322Date("Mon, 30 Feb 2026 12:00:00 +0000"), null);
  assert.equal(parseRFC5322Date("not a timestamp"), null);

  const mon = Date.UTC(2026, 11, 7, 11, 17, 5);
  const wed = Date.UTC(2026, 11, 9, 18, 32, 56);
  const delayed = {
    internalDate: String(mon),
    payload: {
      headers: [
        { name: "Received", value: "by 2002:a05:7022:1 with SMTP id x; Wed, 9 Dec 2026 10:32:56 -0800 (PST)" },
        { name: "Received", value: "from relay.example.net; Mon, 7 Dec 2026 03:17:13 -0800 (PST)" },
        { name: "Date", value: "Mon, 7 Dec 2026 11:17:05 -0000" },
      ],
    },
  };
  assert.equal(effectiveMessageDate(delayed, { now: wed + 60_000 }), wed);
  const future = {
    internalDate: String(mon),
    payload: { headers: [{ name: "Received", value: "by mx; Thu, 10 Dec 2026 12:00:00 +0000" }] },
  };
  assert.equal(effectiveMessageDate(future, { now: wed }), mon);
  const migrated = {
    internalDate: String(mon),
    payload: { headers: [{ name: "Received", value: "by mx; Sun, 6 Dec 2026 12:00:00 +0000" }] },
  };
  assert.equal(effectiveMessageDate(migrated, { now: wed }), mon);
});

test("delayed mail uses topmost Received delivery time and minimal reads never regress it", async () => {
  const { DatabaseSync } = await import("node:sqlite");
  const { sqlitePort } = await import("../src/adapters/spaces-sqlite.js");
  const port = sqlitePort(new DatabaseSync(":memory:"));
  box.migrate(port);
  const mon = Date.UTC(2026, 11, 7, 11, 17, 5);
  const wed = Date.UTC(2026, 11, 9, 18, 32, 56);

  box.applyRead(port, {
    id: "m-delayed",
    threadId: "t-delayed",
    historyId: "100",
    internalDate: String(mon),
    labelIds: ["INBOX", "UNREAD"],
    payload: {
      headers: [
        { name: "Received", value: "by mx.plan.example with SMTP; Wed, 9 Dec 2026 10:32:56 -0800 (PST)" },
        { name: "Received", value: "from group.example; Mon, 7 Dec 2026 03:17:12 -0800 (PST)" },
      ],
    },
  }, { floor: 100, now: wed + 1_000 });
  assert.equal(box.feed(port, { after: null, limit: 10 }).entries[0].date, wed);

  box.applyRead(port, {
    id: "m-delayed",
    threadId: "t-delayed",
    historyId: "200",
    internalDate: String(mon),
    labelIds: ["INBOX"],
  }, { floor: 200, now: wed + 2_000 });
  assert.equal(box.feed(port, { after: null, limit: 10 }).entries[0].date, wed);

  box.applyRead(port, {
    id: "m-late-full",
    threadId: "t-late-full",
    historyId: "300",
    internalDate: String(mon),
    labelIds: ["INBOX", "UNREAD"],
  }, { floor: 300, now: wed + 3_000 });
  assert.equal(box.feed(port, { after: null, limit: 10 }).entries.find((e) => e.id === "m-late-full").date, mon);

  box.applyRead(port, {
    id: "m-late-full",
    threadId: "t-late-full",
    historyId: "250",
    internalDate: String(mon),
    labelIds: ["INBOX", "UNREAD"],
    payload: {
      headers: [{ name: "Received", value: "by mx.plan.example; Wed, 9 Dec 2026 10:32:56 -0800 (PST)" }],
    },
  }, { floor: 250, now: wed + 4_000 });
  assert.equal(box.feed(port, { after: null, limit: 10 }).entries.find((e) => e.id === "m-late-full").date, wed);
});

test("Mailbox.contents batches 50 IDs in 10 or fewer SQLite statements using primary key lookups", async () => {
  const db = new DatabaseSync(":memory:");
  const basePort = sqlitePort(db);
  let recording = false;
  const executed = [];
  const plans = [];
  const port = {
    exec(sql, ...args) {
      if (recording) {
        executed.push({ sql, args });
        if (/^\s*(SELECT|UPDATE|DELETE)\b/i.test(sql)) {
          plans.push({
            sql,
            details: db.prepare(`EXPLAIN QUERY PLAN ${sql}`).all(...args).map((r) => r.detail).join("\n"),
          });
        }
      }
      return basePort.exec(sql, ...args);
    },
    transaction(fn) {
      return basePort.transaction(fn);
    },
  };
  let clock = Date.UTC(2026, 9, 15);
  const s = setup();
  const mb = createMailbox({
    port,
    deps: { ...s.deps, db: { ...s.deps.db, run: async () => {} }, now: () => clock },
    vault: createVault(s.deps.config.tokenKey, s.deps.random),
    blobs: s.deps.blobs,
    alarm: { set() {} },
  });
  await mb.ensure({ sub: "sub-noor", email: EMAIL, account: "acc-1" });
  const ids = [];
  for (let i = 1; i <= 50; i++) {
    const id = `m${i}`;
    ids.push(id);
    box.applyRead(port, { id, threadId: `t${i}`, labelIds: ["INBOX"], historyId: String(100 + i), internalDate: String(clock) }, { now: clock });
    box.markCached(port, id, 2000 + i, clock);
    if (i % 2 === 0) box.textDone(port, id, 1, 500 + i);
  }
  box.applyRead(port, { id: "m-gone", threadId: "t-gone", labelIds: ["INBOX"], historyId: "200", internalDate: String(clock) }, { now: clock });
  box.applyGone(port, "m-gone", { now: clock });
  box.applyRead(port, { id: "m-uncached", threadId: "t-uncached", labelIds: ["INBOX"], historyId: "201", internalDate: String(clock) }, { now: clock });

  clock += 60_000;
  recording = true;
  const states = await mb.contents(ids);
  recording = false;

  assert.equal(states.length, 50);
  assert.deepEqual(states.map((st) => st.id), ids);
  assert.ok(executed.length <= 10, `expected <= 10 SQLite statements for 50 IDs, got ${executed.length}`);
  assert.equal(states[0].bytes, 2001);
  assert.equal(states[0].textKey, undefined);
  assert.equal(states[1].bytes, 2002);
  assert.equal(states[1].textBytes, 502);
  assert.ok(states[1].textKey);
  assert.equal(basePort.exec("SELECT used_at FROM msg WHERE id = ?", "m1")[0].used_at, clock);
  assert.equal(basePort.exec("SELECT used_at FROM msg WHERE id = ?", "m50")[0].used_at, clock);

  const batchedPlans = plans.filter((p) => p.sql.includes("IN ("));
  assert.equal(batchedPlans.length, 3);
  for (const plan of batchedPlans) {
    assert.match(plan.details, /SEARCH/, `${plan.sql} -> ${plan.details}`);
    assert.doesNotMatch(plan.details, /\bSCAN\b/, `${plan.sql} -> ${plan.details}`);
  }

  const mixed = await mb.contents(["m-gone", "m-uncached", "m-missing", "m2"]);
  assert.deepEqual(mixed.map((st) => ({ id: st.id, gone: st.gone, missing: st.missing, hasKey: Boolean(st.key) })), [
    { id: "m-gone", gone: true, missing: undefined, hasKey: false },
    { id: "m-uncached", gone: undefined, missing: true, hasKey: false },
    { id: "m-missing", gone: undefined, missing: true, hasKey: false },
    { id: "m2", gone: undefined, missing: undefined, hasKey: true },
  ]);

  plans.length = 0;
  recording = true;
  await mb.lost(["m1", "m2", "m3"]);
  recording = false;
  const lostPlans = plans.filter((p) => p.sql.includes("IN ("));
  assert.equal(lostPlans.length, 3);
  for (const plan of lostPlans) {
    assert.match(plan.details, /SEARCH/, `${plan.sql} -> ${plan.details}`);
    assert.doesNotMatch(plan.details, /\bSCAN\b/, `${plan.sql} -> ${plan.details}`);
  }
  assert.equal(basePort.exec("SELECT cached FROM msg WHERE id = ?", "m2")[0].cached, 0);
  assert.equal(basePort.exec("SELECT state FROM text WHERE id = ?", "m2").length, 0);
});

test("mailContent pre-slices cached bytes, preserves order, falls back on text errors, cancels overflow streams, and batches lost", async () => {
  const s = setup();
  const vault = createVault(s.deps.config.tokenKey, s.deps.random);
  s.google.person("noor", "sub-noor", EMAIL, "mail-noor", { scopes: "https://www.googleapis.com/auth/gmail.modify" });
  const user = (await s.signIn("noor", device("device-phone", { capabilities: ["mail"] }))).json;
  await s.db.run("INSERT INTO feature_access VALUES (?,?,1,NULL,?)", user.account.id, "email", s.now());
  await s.db.run("INSERT INTO mail_mailboxes (google_sub, account_id, created_at, read_at) VALUES (?, ?, ?, ?)", "sub-noor", user.account.id, s.now(), s.now());

  const enc = new TextEncoder();
  const store = new Map();
  const sealInto = async (key, aad, value, sizeOverride) => {
    const sealed = await vault.sealBytes(aad, enc.encode(JSON.stringify(value)));
    store.set(key, { bytes: sealed, size: sizeOverride ?? sealed.length });
  };
  const keyOf = (id, att = null) => contentKey("sub-noor", id, att);
  const aadOf = (id, att = null) => contentAAD("sub-noor", id, att);

  const kCorrupt1 = await keyOf("m-corrupt-1");
  const kCorrupt1Text = await keyOf("m-corrupt-1", TEXT_KEY);
  const kOk1 = await keyOf("m-ok-1");
  const kOk1Text = await keyOf("m-ok-1", TEXT_KEY);
  const kCorrupt2 = await keyOf("m-corrupt-2");
  const kOk2 = await keyOf("m-ok-2");
  const kOk2Text = await keyOf("m-ok-2", TEXT_KEY);
  const kLater = await keyOf("m-later");

  store.set(kCorrupt1, { bytes: new Uint8Array([1, 2, 3, 4]), size: 4 });
  await sealInto(kCorrupt1Text, aadOf("m-corrupt-1", TEXT_KEY), { version: 1, parts: [{ partId: "1", name: "a.txt", text: "unused" }] });
  await sealInto(kOk1, aadOf("m-ok-1"), { id: "m-ok-1", labelIds: ["OLD"], historyId: "1" });
  store.set(kOk1Text, { bytes: new Uint8Array([9, 9, 9]), size: 3 });
  await sealInto(kOk2, aadOf("m-ok-2"), { id: "m-ok-2", labelIds: ["OLD"], historyId: "2" });
  await sealInto(kOk2Text, aadOf("m-ok-2", TEXT_KEY), { version: 1, parts: [{ partId: "2", name: "notes.txt", text: "hello" }] });
  await sealInto(kLater, aadOf("m-later"), { id: "m-later" });

  const requestedKeys = [];
  const cancelledKeys = [];
  const lostCalls = [];
  const fakeBlobs = {
    async get(key) {
      requestedKeys.push(key);
      const item = store.get(key);
      if (!item) return null;
      let sent = false;
      const body = new ReadableStream({
        pull(controller) {
          if (!sent) {
            sent = true;
            controller.enqueue(item.bytes);
            controller.close();
          }
        },
        cancel() {
          cancelledKeys.push(key);
        },
      });
      return { body, size: item.size };
    },
  };
  const fakeMailbox = {
    async contents() {
      return [
        { id: "m-gone", gone: true },
        { id: "m-uncached", missing: true },
        { id: "m-corrupt-1", key: kCorrupt1, aad: aadOf("m-corrupt-1"), bytes: 100, textKey: kCorrupt1Text, textAAD: aadOf("m-corrupt-1", TEXT_KEY), textBytes: 100, known: true, labels: ["INBOX"], history: 10 },
        { id: "m-ok-1", key: kOk1, aad: aadOf("m-ok-1"), bytes: 3 * 1024 * 1024, textKey: kOk1Text, textAAD: aadOf("m-ok-1", TEXT_KEY), textBytes: 1 * 1024 * 1024, known: false, labels: [], history: 0 },
        { id: "m-corrupt-2", key: kCorrupt2, aad: aadOf("m-corrupt-2"), bytes: 100, known: true, labels: ["INBOX"], history: 20 },
        { id: "m-ok-2", key: kOk2, aad: aadOf("m-ok-2"), bytes: 3 * 1024 * 1024, textKey: kOk2Text, textAAD: aadOf("m-ok-2", TEXT_KEY), textBytes: 0, known: true, labels: ["INBOX", "STARRED"], history: 999 },
        { id: "m-later", key: kLater, aad: aadOf("m-later"), bytes: 3 * 1024 * 1024, known: true, labels: ["INBOX"], history: 30 },
      ];
    },
    async lost(ids) {
      lostCalls.push(ids);
    },
  };

  const deps = { ...s.deps, blobs: fakeBlobs, mailboxes: { get: () => fakeMailbox } };
  const ids = ["m-gone", "m-uncached", "m-corrupt-1", "m-ok-1", "m-corrupt-2", "m-ok-2", "m-later"];
  const answer = await mailContent(deps, vault, user.account.id, { email: EMAIL, ids });

  assert.equal(answer.status, 200);
  assert.equal(answer.body.version, 1);
  assert.deepEqual(answer.body.messages.map((m) => m.id), ids);
  assert.deepEqual(answer.body.messages[0], { id: "m-gone", gone: true });
  assert.deepEqual(answer.body.messages[1], { id: "m-uncached", missing: true });
  assert.deepEqual(answer.body.messages[2], { id: "m-corrupt-1", missing: true });
  assert.equal(answer.body.messages[3].message.id, "m-ok-1");
  assert.deepEqual(answer.body.messages[3].message.labelIds, ["OLD"]);
  assert.equal(answer.body.messages[3].attachmentText, undefined);
  assert.deepEqual(answer.body.messages[4], { id: "m-corrupt-2", missing: true });
  assert.equal(answer.body.messages[5].message.id, "m-ok-2");
  assert.deepEqual(answer.body.messages[5].message.labelIds, ["INBOX", "STARRED"]);
  assert.equal(answer.body.messages[5].message.historyId, "999");
  assert.deepEqual(answer.body.messages[5].attachmentText, [{ partId: "2", name: "notes.txt", text: "hello" }]);
  assert.deepEqual(answer.body.messages[6], { id: "m-later", later: true });
  assert.equal(requestedKeys.includes(kLater), false);
  assert.equal(cancelledKeys.includes(kCorrupt1Text), true);
  assert.deepEqual(lostCalls, [["m-corrupt-1", "m-corrupt-2"]]);

  const kOver1 = await keyOf("m-over-1");
  const kOver2 = await keyOf("m-over-2");
  const kOver2Text = await keyOf("m-over-2", TEXT_KEY);
  await sealInto(kOver1, aadOf("m-over-1"), { id: "m-over-1" }, 5 * 1024 * 1024);
  await sealInto(kOver2, aadOf("m-over-2"), { id: "m-over-2" }, 5 * 1024 * 1024);
  await sealInto(kOver2Text, aadOf("m-over-2", TEXT_KEY), { version: 1, parts: [{ partId: "1", name: "x.txt", text: "x" }] });
  let releaseOver2;
  const over2Gate = new Promise((resolve) => { releaseOver2 = resolve; });
  cancelledKeys.length = 0;
  const overflowBlobs = {
    async get(key) {
      if (key === kOver2 || key === kOver2Text) await over2Gate;
      const result = await fakeBlobs.get(key);
      if (key === kOver1) setTimeout(releaseOver2, 10);
      return result;
    },
  };
  const overflowMailbox = {
    async contents() {
      return [
        { id: "m-over-1", key: kOver1, aad: aadOf("m-over-1"), bytes: 1000, known: true, labels: ["INBOX"], history: 1 },
        { id: "m-over-2", key: kOver2, aad: aadOf("m-over-2"), bytes: 1000, textKey: kOver2Text, textAAD: aadOf("m-over-2", TEXT_KEY), textBytes: 100, known: true, labels: ["INBOX"], history: 2 },
      ];
    },
    async lost() {},
  };
  const overflowAnswer = await mailContent(
    { ...s.deps, blobs: overflowBlobs, mailboxes: { get: () => overflowMailbox } },
    vault,
    user.account.id,
    { email: EMAIL, ids: ["m-over-1", "m-over-2"] },
  );
  assert.equal(overflowAnswer.status, 200);
  assert.equal(overflowAnswer.body.messages[0].message.id, "m-over-1");
  assert.deepEqual(overflowAnswer.body.messages[1], { id: "m-over-2", later: true });
  assert.ok(cancelledKeys.includes(kOver2), "overflow body stream must be cancelled");
  assert.ok(cancelledKeys.includes(kOver2Text), "overflow attachment text stream must be cancelled");
  assert.equal(CONTENT_BYTES_MOST, 8 * 1024 * 1024);
});

test("mailContent fetches 50 messages with attachment text concurrently under 250 ms at 20 ms R2 delay", async () => {
  const s = setup();
  const vault = createVault(s.deps.config.tokenKey, s.deps.random);
  s.google.person("noor", "sub-noor", EMAIL, "mail-noor", { scopes: "https://www.googleapis.com/auth/gmail.modify" });
  const user = (await s.signIn("noor", device("device-phone", { capabilities: ["mail"] }))).json;
  await s.db.run("INSERT INTO feature_access VALUES (?,?,1,NULL,?)", user.account.id, "email", s.now());
  await s.db.run("INSERT INTO mail_mailboxes (google_sub, account_id, created_at, read_at) VALUES (?, ?, ?, ?)", "sub-noor", user.account.id, s.now(), s.now());

  const enc = new TextEncoder();
  const store = new Map();
  const states = [];
  const ids = [];
  for (let i = 1; i <= 50; i++) {
    const id = `m${i}`;
    ids.push(id);
    const key = await contentKey("sub-noor", id);
    const aad = contentAAD("sub-noor", id);
    const textKey = await contentKey("sub-noor", id, TEXT_KEY);
    const textAAD = contentAAD("sub-noor", id, TEXT_KEY);
    const bodySealed = await vault.sealBytes(aad, enc.encode(JSON.stringify({ id, payload: { headers: [{ name: "Subject", value: `Subject ${id}` }] } })));
    const textSealed = await vault.sealBytes(textAAD, enc.encode(JSON.stringify({ version: 1, parts: [{ partId: "1", name: `file-${i}.txt`, text: `text ${i}` }] })));
    store.set(key, bodySealed);
    store.set(textKey, textSealed);
    states.push({ id, key, aad, bytes: bodySealed.length, textKey, textAAD, textBytes: textSealed.length, known: true, labels: ["INBOX"], history: 100 + i });
  }

  let inFlight = 0;
  let maxConcurrentR2 = 0;
  let totalR2Gets = 0;
  const mockBlobs = {
    async get(key) {
      totalR2Gets++;
      inFlight++;
      if (inFlight > maxConcurrentR2) maxConcurrentR2 = inFlight;
      try {
        await new Promise((resolve) => setTimeout(resolve, 20));
        const bytes = store.get(key);
        if (!bytes) return null;
        return { body: new Blob([bytes]).stream(), size: bytes.length };
      } finally {
        inFlight--;
      }
    },
  };
  const mockMailbox = {
    async contents() { return states; },
    async lost() { assert.fail("no lost blobs expected"); },
  };

  const started = performance.now();
  const answer = await mailContent(
    { ...s.deps, blobs: mockBlobs, mailboxes: { get: () => mockMailbox } },
    vault,
    user.account.id,
    { email: EMAIL, ids },
  );
  const elapsedMs = performance.now() - started;

  assert.equal(answer.status, 200);
  assert.equal(answer.body.messages.length, 50);
  assert.deepEqual(answer.body.messages.map((m) => m.id), ids);
  assert.equal(answer.body.messages[0].message.payload.headers[0].value, "Subject m1");
  assert.equal(answer.body.messages[49].attachmentText[0].text, "text 50");
  assert.equal(totalR2Gets, 100);
  assert.ok(maxConcurrentR2 > 1, `expected concurrent R2 reads, got maxConcurrentR2=${maxConcurrentR2}`);
  assert.ok(maxConcurrentR2 <= CONTENT_FETCH_CONCURRENCY * 2, `expected bounded R2 concurrency <= ${CONTENT_FETCH_CONCURRENCY * 2}, got ${maxConcurrentR2}`);
  assert.ok(elapsedMs < 250, `expected 50-message batch < 250 ms at 20 ms R2 delay, got ${elapsedMs.toFixed(1)} ms`);
});

test("senderPolicy and fresh feed do not stall behind active senderBackfill", async () => {
  const t = await mailbox({ count: 6, labels: () => ["INBOX"] });
  for (let i = 1; i <= 6; i++) t.gmail.messages.get(`m${i}`).from = `sender${i}@shop.example`;
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  const { cursor } = await t.all(t.phone);
  const dbPath = `${t.s.dir}/mailboxes/${await sha256Hex("sub-noor")}.sqlite`;
  const rawDb = new DatabaseSync(dbPath);
  rawDb.exec("DELETE FROM meta WHERE key = 'sender_backfill'");
  rawDb.close();
  const realGet = t.s.deps.blobs.get.bind(t.s.deps.blobs);
  let release;
  const gate = new Promise((resolve) => { release = resolve; });
  let startedResolve;
  const started = new Promise((resolve) => { startedResolve = resolve; });
  let held = false;
  t.s.deps.blobs.get = async (key) => {
    if (!held && key.startsWith("mail/")) {
      held = true;
      startedResolve();
      await gate;
    }
    return realGet(key);
  };
  await t.s.mailboxes.get("sub-noor").arm(t.s.now());
  const runTask = t.s.mailboxes.due();
  await started;
  const policyRes = await policyRequest(t, t.phone, "spam@shop.example", { blocked: true, revision: 0, operation: policyOperation(101) });
  assert.equal(policyRes.status, 200);
  assert.equal(policyRes.json.blocked, true);
  t.gmail.modify("m1", [], ["INBOX"]);
  t.s.advance(3_000);
  const feedRes = await t.feed(t.phone, { after: cursor, fresh: true });
  assert.equal(feedRes.status, 200);
  assert.deepEqual(t.latest(feedRes.json.entries).get("m1").labels, []);
  t.gmail.remove("m2");
  t.s.advance(3_000);
  const dropRes = await t.feed(t.phone, { after: feedRes.json.cursor, fresh: true });
  assert.equal(dropRes.status, 200);
  assert.equal(t.latest(dropRes.json.entries).get("m2").deleted, true);
  release();
  await runTask;
  t.s.deps.blobs.get = realGet;
});

test("senderPolicy and fresh feed do not stall behind active textStep and tolerate concurrent dropContent", async () => {
  const t = await mailbox({ count: 3, labels: () => ["INBOX"] });
  t.gmail.messages.get("m1").attachments = [{ filename: "report.pdf", text: "quarterly numbers" }];
  let release;
  const gate = new Promise((resolve) => { release = resolve; });
  let startedResolve;
  const started = new Promise((resolve) => { startedResolve = resolve; });
  let held = false;
  t.s.deps.ai = {
    async toMarkdown(doc) {
      if (!held) {
        held = true;
        startedResolve();
        await gate;
      }
      return { name: doc.name, format: "markdown", data: "extracted text" };
    },
  };
  assert.equal((await t.feed(t.phone)).status, 200);
  const runTask = t.drain(async () => (await t.status())?.counts.textTodo === 0, 50);
  await started;
  const policyRes = await policyRequest(t, t.phone, "pdfspam@shop.example", { blocked: true, revision: 0, operation: policyOperation(102) });
  assert.equal(policyRes.status, 200);
  assert.equal(policyRes.json.blocked, true);
  t.gmail.modify("m2", [], ["INBOX"]);
  t.gmail.remove("m1");
  t.s.advance(3_000);
  const feedRes = await t.feed(t.phone, { fresh: true });
  assert.equal(feedRes.status, 200);
  const entries = t.latest(feedRes.json.entries);
  assert.deepEqual(entries.get("m2").labels, []);
  assert.equal(entries.get("m1").deleted, true);
  release();
  await runTask;
  const textKey = `mail/${await sha256Hex("sub-noor")}/${await sha256Hex("m1")}/a-${await sha256Hex("banana-attachment-text-v1")}`;
  assert.equal(await t.s.deps.blobs.head(textKey), null);
});

test("fetchNext yields syncLock early when an interactive fresh feed arrives mid-batch", async () => {
  const t = await mailbox({ count: 6, labels: () => ["INBOX"] });
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  for (let i = 7; i <= 10; i++) t.gmail.add(`m${i}`, ["INBOX"]);
  t.s.advance(11_000);
  assert.equal((await t.feed(t.phone, { fresh: true })).status, 200);
  const realRead = t.s.google.mailRead;
  let release;
  const gate = new Promise((resolve) => { release = resolve; });
  let startedResolve;
  const started = new Promise((resolve) => { startedResolve = resolve; });
  let fullCount = 0;
  let freshDoneAtFullCount = null;
  t.s.google.mailRead = async (token, request) => {
    if (request.resource === "message" && request.query.some((q) => q.name === "format" && q.value === "full")) {
      fullCount++;
      if (fullCount === 1) {
        startedResolve();
        await gate;
      }
    }
    return realRead(token, request);
  };
  await t.s.mailboxes.get("sub-noor").arm(t.s.now());
  const runTask = t.s.mailboxes.due();
  await started;
  t.s.advance(3_000);
  const feedTask = t.feed(t.phone, { fresh: true }).then((res) => {
    freshDoneAtFullCount = fullCount;
    return res;
  });
  await new Promise((resolve) => setImmediate(resolve));
  release();
  const [feedRes] = await Promise.all([feedTask, runTask]);
  assert.equal(feedRes.status, 200);
  assert.equal(freshDoneAtFullCount, 1);
  t.s.google.mailRead = realRead;
});

test("background alarm steps throw Retry instead of sleeping when pacing is backed up", async () => {
  const t = await mailbox({ count: 2, labels: () => ["INBOX"] });
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  let sleepCalls = 0;
  const realSleep = t.s.deps.sleep;
  t.s.deps.sleep = async (ms) => { sleepCalls++; return realSleep(ms); };
  const start = t.s.now();
  await t.s.db.run("UPDATE mail_read_pacing SET next_at = ? WHERE google_sub = 'sub-noor'", start + 8_000);
  await t.s.mailboxes.get("sub-noor").wake();
  await t.s.mailboxes.due();
  assert.equal(sleepCalls, 0);
  assert.ok(t.s.mailboxes.wakes()["sub-noor"] >= start + 8_000);
  t.s.deps.sleep = realSleep;
});

test("wipe during active maintenanceLock leaves no orphaned rows, blobs, or unhandled rejections", async () => {
  const t = await mailbox({ count: 3, labels: () => ["INBOX"] });
  t.gmail.messages.get("m1").attachments = [{ filename: "contract.pdf", text: "terms" }];
  let release;
  const gate = new Promise((resolve) => { release = resolve; });
  let startedResolve;
  const started = new Promise((resolve) => { startedResolve = resolve; });
  t.s.deps.ai = {
    async toMarkdown(doc) {
      startedResolve();
      await gate;
      return { name: doc.name, format: "markdown", data: "converted" };
    },
  };
  assert.equal((await t.feed(t.phone)).status, 200);
  const runTask = t.drain(async () => (await t.status()) === null, 50);
  await started;
  const wipeTask = t.s.mailboxes.get("sub-noor").wipe();
  await new Promise((resolve) => setImmediate(resolve));
  release();
  await Promise.all([wipeTask, runTask]);
  const prefix = `mail/${await sha256Hex("sub-noor")}/`;
  assert.deepEqual(await t.s.deps.blobs.list(prefix, 100), []);
  assert.equal(await t.status(), null);
  assert.equal(await t.s.count("mail_mailboxes"), 0);
});

test("Mailbox sync, backfill, alert clear, dropContent, and wipe run with bounded concurrency", async () => {
  const delay = (ms = 20) => new Promise((resolve) => setTimeout(resolve, ms));
  const track = (fn, ms = 20) => {
    let calls = 0;
    let inFlight = 0;
    let peak = 0;
    const wrapped = async (...args) => {
      calls++;
      inFlight++;
      if (inFlight > peak) peak = inFlight;
      try {
        await delay(ms);
        return await fn(...args);
      } finally {
        inFlight--;
      }
    };
    return { wrapped, stats: () => ({ calls, peak }) };
  };

  {
    const t = await mailbox({ count: 10, labels: () => ["INBOX"] });
    assert.equal((await t.feed(t.phone)).status, 200);
    await t.drain(t.settled);
    await t.s.mailboxes.get("sub-noor").noteAction(Array.from({ length: 10 }, (_, i) => `m${i + 1}`));
    const realRead = t.s.google.mailRead;
    let calls = 0, inFlight = 0, peak = 0;
    t.s.google.mailRead = async (token, req) => {
      if (req.resource === "message") {
        calls++;
        inFlight++;
        if (inFlight > peak) peak = inFlight;
        try {
          await delay(20);
          return await realRead(token, req);
        } finally {
          inFlight--;
        }
      }
      return realRead(token, req);
    };
    const started = performance.now();
    await t.s.mailboxes.get("sub-noor").arm(t.s.now());
    await t.s.mailboxes.due();
    const elapsed = performance.now() - started;
    t.s.google.mailRead = realRead;
    assert.equal(calls, 10);
    assert.ok(peak > 1 && peak <= MAX_GOOGLE_CONCURRENCY, `verifyBatch peak=${peak}`);
    assert.ok(elapsed < 180, `verifyBatch took ${elapsed.toFixed(1)} ms`);
  }

  {
    const t = await mailbox({ count: 2, labels: () => ["INBOX"], config: { mailFetchConcurrency: 2 } });
    assert.equal((await t.feed(t.phone)).status, 200);
    await t.drain(t.settled);
    for (let i = 3; i <= 6; i++) t.gmail.add(`m${i}`, ["INBOX"]);
    t.s.advance(11_000);
    assert.equal((await t.feed(t.phone, { fresh: true })).status, 200);
    const realRead = t.s.google.mailRead;
    const inst = track((token, req) => realRead(token, req));
    t.s.google.mailRead = inst.wrapped;
    const started = performance.now();
    await t.s.mailboxes.get("sub-noor").arm(t.s.now());
    await t.s.mailboxes.due();
    const elapsed = performance.now() - started;
    t.s.google.mailRead = realRead;
    const stats = inst.stats();
    assert.equal(stats.calls, 4);
    assert.ok(stats.peak > 1 && stats.peak <= FETCH_CONCURRENCY, `fetch peak=${stats.peak}`);
    assert.ok(elapsed < 180, `syncStep fetch took ${elapsed.toFixed(1)} ms`);
  }

  {
    const t = await mailbox({ count: 4, labels: () => ["INBOX", "UNREAD"] });
    assert.equal((await t.feed(t.phone)).status, 200);
    await t.drain(t.settled);
    t.s.advance(10 * 60_000 + 1000);
    assert.equal((await t.feed(t.phone, { fresh: true })).status, 200);
    const realRead = t.s.google.mailRead;
    let calls = 0, inFlight = 0, peak = 0;
    t.s.google.mailRead = async (token, req) => {
      if (req.resource === "messages") {
        calls++;
        inFlight++;
        if (inFlight > peak) peak = inFlight;
        try {
          await delay(20);
          return await realRead(token, req);
        } finally {
          inFlight--;
        }
      }
      return realRead(token, req);
    };
    await t.s.mailboxes.get("sub-noor").arm(t.s.now());
    await t.s.mailboxes.due();
    t.s.google.mailRead = realRead;
    assert.equal(calls, 2);
    assert.equal(peak, 2);
  }

  {
    const t = await mailbox({ count: 24, labels: () => ["INBOX"] });
    for (let i = 1; i <= 24; i++) t.gmail.messages.get(`m${i}`).from = `s${i}@shop.example`;
    assert.equal((await t.feed(t.phone)).status, 200);
    await t.drain(t.settled);
    const dbPath = `${t.s.dir}/mailboxes/${await sha256Hex("sub-noor")}.sqlite`;
    const raw = new DatabaseSync(dbPath);
    raw.exec("DELETE FROM meta WHERE key = 'sender_backfill'");
    raw.close();
    const realGet = t.s.deps.blobs.get.bind(t.s.deps.blobs);
    const inst = track((key) => realGet(key));
    t.s.deps.blobs.get = inst.wrapped;
    const started = performance.now();
    await t.s.mailboxes.get("sub-noor").arm(t.s.now());
    await t.s.mailboxes.due();
    const elapsed = performance.now() - started;
    t.s.deps.blobs.get = realGet;
    const stats = inst.stats();
    assert.equal(stats.calls, 24);
    assert.ok(stats.peak > 1 && stats.peak <= SENDER_BACKFILL_CONCURRENCY, `senderBackfill peak=${stats.peak}`);
    assert.ok(elapsed < 300, `senderBackfill took ${elapsed.toFixed(1)} ms`);
  }

  {
    const t = await mailbox({ count: 16, labels: () => ["INBOX"] });
    assert.equal((await t.feed(t.phone)).status, 200);
    await t.drain(t.settled);
    for (let i = 1; i <= 16; i++) t.gmail.remove(`m${i}`);
    t.s.advance(11_000);
    const realList = t.s.deps.blobs.list.bind(t.s.deps.blobs);
    const realDelete = t.s.deps.blobs.delete.bind(t.s.deps.blobs);
    const listInst = track((prefix, limit) => realList(prefix, limit));
    const deleteInst = track((key) => realDelete(key));
    t.s.deps.blobs.list = listInst.wrapped;
    t.s.deps.blobs.delete = deleteInst.wrapped;
    const started = performance.now();
    assert.equal((await t.feed(t.phone, { fresh: true })).status, 200);
    const elapsed = performance.now() - started;
    t.s.deps.blobs.list = realList;
    t.s.deps.blobs.delete = realDelete;
    const ls = listInst.stats();
    const ds = deleteInst.stats();
    assert.equal(ls.calls, 16);
    assert.equal(ds.calls, 16);
    assert.ok(ls.peak > 1 && ls.peak <= R2_CONCURRENCY, `dropContent list peak=${ls.peak}`);
    assert.ok(ds.peak > 1 && ds.peak <= R2_CONCURRENCY, `dropContent delete peak=${ds.peak}`);
    assert.ok(elapsed < 350, `dropContent took ${elapsed.toFixed(1)} ms`);
  }

  {
    const t = await mailbox({ count: 24, labels: () => ["INBOX"] });
    assert.equal((await t.feed(t.phone)).status, 200);
    await t.drain(t.settled);
    const realDelete = t.s.deps.blobs.delete.bind(t.s.deps.blobs);
    const inst = track((key) => realDelete(key));
    t.s.deps.blobs.delete = inst.wrapped;
    const started = performance.now();
    await t.s.mailboxes.get("sub-noor").wipe();
    const elapsed = performance.now() - started;
    t.s.deps.blobs.delete = realDelete;
    const stats = inst.stats();
    assert.equal(stats.calls, 24);
    assert.ok(stats.peak > 1 && stats.peak <= R2_CONCURRENCY, `wipe peak=${stats.peak}`);
    assert.ok(elapsed < 300, `wipe took ${elapsed.toFixed(1)} ms`);
  }

  {
    const t = await mailbox({ count: 12, labels: () => ["INBOX", "UNREAD"], push: true });
    await t.s.db.run("UPDATE devices SET capabilities = ?", JSON.stringify(["mail", "mailAlerts"]));
    assert.equal((await t.feed(t.phone)).status, 200);
    await t.drain(t.settled);
    const recent = Array.from({ length: 12 }, (_, i) => ({ id: `m${i + 1}`, thread: `t-m${i + 1}` }));
    const dbPath = `${t.s.dir}/mailboxes/${await sha256Hex("sub-noor")}.sqlite`;
    const raw = new DatabaseSync(dbPath);
    raw.prepare("INSERT INTO meta (key, value) VALUES ('mail_alerts', ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value")
      .run(JSON.stringify({ recent, burst: [], burstCount: 0 }));
    raw.close();
    for (let i = 1; i <= 12; i++) t.gmail.modify(`m${i}`, [], ["UNREAD"]);
    t.s.advance(11_000);
    const realSend = t.s.apns.send.bind(t.s.apns);
    let calls = 0, inFlight = 0, peak = 0;
    const collapseIds = new Set();
    t.s.apns.send = async (p) => {
      calls++;
      inFlight++;
      if (inFlight > peak) peak = inFlight;
      collapseIds.add(p.collapseId);
      try {
        await delay(20);
        if (p.collapseId === "mail-clear:m3") throw new Error("apns transient");
        return await realSend(p);
      } finally {
        inFlight--;
      }
    };
    assert.equal((await t.feed(t.phone, { fresh: true })).status, 200);
    t.s.apns.send = realSend;
    assert.equal(collapseIds.size, 12);
    assert.ok(calls >= 12);
    assert.ok(peak > 1 && peak <= ALERT_CLEAR_CONCURRENCY * 2, `alert clear peak=${peak}`);
  }
});

test("urgentFeeds prevents new items from starting in verifyBatch and syncStep fetch batches", async () => {
  {
    const concurrency = 3;
    const t = await mailbox({ count: 10, labels: () => ["INBOX"], config: { mailVerifyConcurrency: concurrency } });
    assert.equal((await t.feed(t.phone)).status, 200);
    await t.drain(t.settled);
    await t.s.mailboxes.get("sub-noor").noteAction(Array.from({ length: 10 }, (_, i) => `m${i + 1}`));
    const realRead = t.s.google.mailRead;
    let release;
    const gate = new Promise((resolve) => { release = resolve; });
    let batchReadyResolve;
    const batchReady = new Promise((resolve) => { batchReadyResolve = resolve; });
    let verifyReads = 0;
    let readsWhenFreshDone = null;
    t.s.google.mailRead = async (token, req) => {
      if (req.resource === "message") {
        verifyReads++;
        if (verifyReads <= concurrency) {
          if (verifyReads === concurrency) batchReadyResolve();
          await gate;
        }
      }
      return realRead(token, req);
    };
    await t.s.mailboxes.get("sub-noor").arm(t.s.now());
    const runTask = t.s.mailboxes.due();
    await batchReady;
    t.s.advance(3_000);
    const feedTask = t.s.mailboxes.get("sub-noor").feed({ after: null, limit: 10, fresh: true }).then((res) => {
      readsWhenFreshDone = verifyReads;
      return res;
    });
    release();
    const [feedRes] = await Promise.all([feedTask, runTask]);
    assert.equal(feedRes.ready, true);
    assert.equal(readsWhenFreshDone, concurrency);
    t.s.google.mailRead = realRead;
  }

  {
    const t = await mailbox({ count: 2, labels: () => ["INBOX"], config: { mailFetchConcurrency: 2 } });
    assert.equal((await t.feed(t.phone)).status, 200);
    await t.drain(t.settled);
    for (let i = 3; i <= 6; i++) t.gmail.add(`m${i}`, ["INBOX"]);
    t.s.advance(11_000);
    assert.equal((await t.feed(t.phone, { fresh: true })).status, 200);
    const realRead = t.s.google.mailRead;
    let release;
    const gate = new Promise((resolve) => { release = resolve; });
    let batchReadyResolve;
    const batchReady = new Promise((resolve) => { batchReadyResolve = resolve; });
    let fullReads = 0;
    let readsWhenFreshDone = null;
    t.s.google.mailRead = async (token, req) => {
      if (req.resource === "message" && req.query.some((q) => q.name === "format" && q.value === "full")) {
        fullReads++;
        if (fullReads <= 2) {
          if (fullReads === 2) batchReadyResolve();
          await gate;
        }
      }
      return realRead(token, req);
    };
    await t.s.mailboxes.get("sub-noor").arm(t.s.now());
    const runTask = t.s.mailboxes.due();
    await batchReady;
    t.s.advance(3_000);
    const feedTask = t.s.mailboxes.get("sub-noor").feed({ after: null, limit: 10, fresh: true }).then((res) => {
      readsWhenFreshDone = fullReads;
      return res;
    });
    release();
    const [feedRes] = await Promise.all([feedTask, runTask]);
    assert.equal(feedRes.ready, true);
    assert.equal(readsWhenFreshDone, 2);
    t.s.google.mailRead = realRead;
  }
});

test("concurrent verifyBatch and syncStep fetch preserve Retry, Paced, and Unauthorized semantics", async () => {
  {
    const t = await mailbox({ count: 2, labels: () => ["INBOX"] });
    assert.equal((await t.feed(t.phone)).status, 200);
    await t.drain(t.settled);
    for (let i = 3; i <= 6; i++) t.gmail.add(`m${i}`, ["INBOX"]);
    t.s.advance(11_000);
    assert.equal((await t.feed(t.phone, { fresh: true })).status, 200);
    const realRead = t.s.google.mailRead;
    t.s.google.mailRead = async (token, req) => {
      if (req.resource === "message" && req.id === "m4") return { status: 500, body: { error: { code: 500 } } };
      return realRead(token, req);
    };
    const start = t.s.now();
    await t.s.mailboxes.get("sub-noor").arm(start);
    await t.s.mailboxes.due();
    t.s.google.mailRead = realRead;
    const dbPath = `${t.s.dir}/mailboxes/${await sha256Hex("sub-noor")}.sqlite`;
    const raw = new DatabaseSync(dbPath);
    const row = raw.prepare("SELECT prio FROM fetch WHERE id = 'm4'").get();
    raw.close();
    assert.equal(row.prio, 11);
    assert.ok(t.s.mailboxes.wakes()["sub-noor"] >= start + 60_000);
  }

  {
    const t = await mailbox({ count: 2, labels: () => ["INBOX"] });
    assert.equal((await t.feed(t.phone)).status, 200);
    await t.drain(t.settled);
    for (let i = 3; i <= 6; i++) t.gmail.add(`m${i}`, ["INBOX"]);
    t.s.advance(11_000);
    assert.equal((await t.feed(t.phone, { fresh: true })).status, 200);
    const start = t.s.now();
    await t.s.db.run("UPDATE mail_read_pacing SET next_at = ? WHERE google_sub = 'sub-noor'", start + 8_000);
    await t.s.mailboxes.get("sub-noor").arm(start);
    await t.s.mailboxes.due();
    const dbPath = `${t.s.dir}/mailboxes/${await sha256Hex("sub-noor")}.sqlite`;
    const raw = new DatabaseSync(dbPath);
    const rows = raw.prepare("SELECT id, prio FROM fetch ORDER BY id").all();
    raw.close();
    assert.equal(rows.length, 4);
    assert.ok(rows.every((r) => r.prio === 1));
    assert.ok(t.s.mailboxes.wakes()["sub-noor"] >= start + 8_000);
  }

  {
    const t = await mailbox({ count: 4, labels: () => ["INBOX"] });
    assert.equal((await t.feed(t.phone)).status, 200);
    await t.drain(t.settled);
    await t.s.mailboxes.get("sub-noor").noteAction(["m1", "m2", "m3", "m4"]);
    const realRead = t.s.google.mailRead;
    t.s.google.mailRead = async (token, req) => {
      if (req.resource === "message" && req.id === "m2") return { status: 401, body: { error: { code: 401 } } };
      return realRead(token, req);
    };
    await t.s.mailboxes.get("sub-noor").arm(t.s.now());
    await t.s.mailboxes.due();
    t.s.google.mailRead = realRead;
    assert.equal(await t.status(), null);
  }
});

test("interactive content read does not stall behind a blocked message modify or pacing delay", async () => {
  const t = await mailbox(), sender = "offers@shop.example";
  await policyRequest(t, t.phone, sender, { blocked: true, revision: 0, operation: policyOperation(1) });
  t.gmail.add("blocked", ["INBOX"]);
  Object.assign(t.gmail.messages.get("blocked"), { from: sender, internalDate: t.s.now() + 1000 });
  t.gmail.add("good", ["INBOX"]);
  Object.assign(t.gmail.messages.get("good"), { from: "friend@example.com", internalDate: t.s.now() + 1000 });
  let began, release;
  const started = new Promise((resolve) => { began = resolve; });
  const gate = new Promise((resolve) => { release = resolve; });
  t.s.google.mailMutation = async (...args) => {
    began();
    await new Promise((resolve) => setTimeout(resolve, 250));
    await gate;
    return t.gmail.mailMutation(...args);
  };
  const blockedRead = t.read(t.phone, "blocked");
  await started;
  let goodDone = false;
  const t0 = performance.now();
  const goodRead = await t.read(t.phone, "good");
  const elapsedMS = performance.now() - t0;
  goodDone = true;
  assert.equal(goodDone, true);
  assert.equal(goodRead.status, 200);
  assert.equal(goodRead.json.id, "good");
  assert.ok(elapsedMS < 150, `expected unrelated content read without policyLock stall, took ${Math.round(elapsedMS)} ms`);
  release();
  const blockedRes = await blockedRead;
  assert.equal(blockedRes.status, 200);
  assert.ok(t.gmail.messages.get("blocked").labels.has("SPAM"));
  assert.equal(t.gmail.messages.get("blocked").labels.has("INBOX"), false);
});

test("concurrent verifyBatch workers process unrelated messages in parallel during blocked-sender modify", async () => {
  const t = await mailbox({ config: { mailVerifyConcurrency: 4 } }), sender = "offers@shop.example";
  await policyRequest(t, t.phone, sender, { blocked: true, revision: 0, operation: policyOperation(1) });
  assert.equal((await t.feed(t.phone)).status, 200);
  await t.drain(t.settled);
  t.gmail.add("v1", ["INBOX"]);
  Object.assign(t.gmail.messages.get("v1"), { from: sender, internalDate: t.s.now() + 1000 });
  for (const id of ["v2", "v3", "v4"]) {
    t.gmail.add(id, ["INBOX"]);
    Object.assign(t.gmail.messages.get(id), { from: "friend@example.com", internalDate: t.s.now() + 1000 });
  }
  await t.s.mailboxes.get("sub-noor").noteAction(["v1", "v2", "v3", "v4"]);
  let began, release;
  const started = new Promise((resolve) => { began = resolve; });
  const gate = new Promise((resolve) => { release = resolve; });
  t.s.google.mailMutation = async (...args) => {
    began();
    await gate;
    return t.gmail.mailMutation(...args);
  };
  const runTask = t.s.mailboxes.due();
  await started;
  const dbPath = `${t.s.dir}/mailboxes/${await sha256Hex("sub-noor")}.sqlite`;
  const waitUntil = async (predicate) => {
    const deadline = Date.now() + 2000;
    while (Date.now() < deadline) {
      if (predicate()) return true;
      await new Promise((resolve) => setTimeout(resolve, 10));
    }
    return false;
  };
  const parallelApplied = await waitUntil(() => {
    const raw = new DatabaseSync(dbPath);
    try {
      const remaining = raw.prepare("SELECT id FROM verify").all().map((r) => r.id);
      return remaining.length === 1 && remaining[0] === "v1";
    } finally {
      raw.close();
    }
  });
  assert.equal(parallelApplied, true, "unrelated verifyBatch workers should complete while v1 modify is blocked");
  release();
  await runTask;
  assert.ok(t.gmail.messages.get("v1").labels.has("SPAM"));
  assert.equal(t.gmail.messages.get("v1").labels.has("INBOX"), false);
  for (const id of ["v2", "v3", "v4"]) assert.ok(t.gmail.messages.get(id).labels.has("INBOX"));
});

test("concurrent enforceSenderPolicy calls for the same message deduplicate modify and retry on transient failure with larger maxWait", async () => {
  {
    const t = await mailbox(), sender = "offers@shop.example";
    await policyRequest(t, t.phone, sender, { blocked: true, revision: 0, operation: policyOperation(1) });
    assert.equal((await t.feed(t.phone)).status, 200);
    await t.drain(t.settled);
    t.gmail.add("dup", ["INBOX"]);
    Object.assign(t.gmail.messages.get("dup"), { from: sender, internalDate: t.s.now() + 1000 });
    await t.s.mailboxes.get("sub-noor").noteAction(["dup"]);
    let began, release;
    const started = new Promise((resolve) => { began = resolve; });
    const gate = new Promise((resolve) => { release = resolve; });
    t.s.google.mailMutation = async (...args) => {
      began();
      await gate;
      return t.gmail.mailMutation(...args);
    };
    const verifyTask = t.s.mailboxes.due();
    await started;
    const readTask = t.read(t.phone, "dup");
    await new Promise((resolve) => setTimeout(resolve, 30));
    release();
    const [readRes] = await Promise.all([readTask, verifyTask]);
    assert.equal(readRes.status, 200);
    assert.equal(t.gmail.writes.filter((w) => w.id === "dup" && w.add?.includes("SPAM")).length, 1);
    const entry = t.latest((await t.all(t.phone)).entries).get("dup");
    assert.ok(entry.labels.includes("SPAM"));
    assert.equal(entry.labels.includes("INBOX"), false);
  }

  {
    const t = await mailbox(), sender = "offers@shop.example";
    await policyRequest(t, t.phone, sender, { blocked: true, revision: 0, operation: policyOperation(1) });
    assert.equal((await t.feed(t.phone)).status, 200);
    await t.drain(t.settled);
    t.gmail.add("retry-msg", ["INBOX"]);
    Object.assign(t.gmail.messages.get("retry-msg"), { from: sender, internalDate: t.s.now() + 1000 });
    await t.s.mailboxes.get("sub-noor").noteAction(["retry-msg"]);
    let began, release, attempts = 0;
    const started = new Promise((resolve) => { began = resolve; });
    const gate = new Promise((resolve) => { release = resolve; });
    t.s.google.mailMutation = async (...args) => {
      attempts++;
      if (attempts === 1) {
        began();
        await gate;
        throw new Error("transient network error");
      }
      return t.gmail.mailMutation(...args);
    };
    const verifyTask = t.s.mailboxes.due();
    await started;
    const readTask = t.read(t.phone, "retry-msg");
    await new Promise((resolve) => setTimeout(resolve, 30));
    release();
    const [readRes] = await Promise.all([readTask, verifyTask]);
    assert.equal(readRes.status, 200);
    assert.equal(attempts, 2);
    assert.ok(t.gmail.messages.get("retry-msg").labels.has("SPAM"));
    assert.equal(t.gmail.messages.get("retry-msg").labels.has("INBOX"), false);
  }
});

test("senderPolicy writes for other senders and wipe do not stall behind in-flight modify and post-wipe completion skips SQLite writes", async () => {
  const t = await mailbox(), sender = "offers@shop.example", other = "other@shop.example";
  await policyRequest(t, t.phone, sender, { blocked: true, revision: 0, operation: policyOperation(1) });
  t.gmail.add("blocked", ["INBOX"]);
  Object.assign(t.gmail.messages.get("blocked"), { from: sender, internalDate: t.s.now() + 1000 });
  let began, release;
  const started = new Promise((resolve) => { began = resolve; });
  const gate = new Promise((resolve) => { release = resolve; });
  t.s.google.mailMutation = async (...args) => {
    began();
    await gate;
    return t.gmail.mailMutation(...args);
  };
  const reading = t.read(t.phone, "blocked");
  await started;
  const blockOther = await policyRequest(t, t.mac, other, { blocked: true, revision: 0, operation: policyOperation(2) });
  assert.equal(blockOther.status, 200);
  assert.equal(blockOther.json.blocked, true);
  const unblockOther = await policyRequest(t, t.mac, other, { blocked: false, revision: 1, operation: policyOperation(3) });
  assert.equal(unblockOther.status, 200);
  assert.equal(unblockOther.json.blocked, false);
  await t.s.mailboxes.get("sub-noor").wipe();
  release();
  const readRes = await reading;
  assert.equal(readRes.status, 403);
  const dbPath = `${t.s.dir}/mailboxes/${await sha256Hex("sub-noor")}.sqlite`;
  const beforeStatus = new DatabaseSync(dbPath);
  const tables = beforeStatus.prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('msg', 'sender_policy_applied')").all();
  beforeStatus.close();
  assert.deepEqual(tables, []);
  assert.equal(await t.status(), null);
  const afterStatus = new DatabaseSync(dbPath);
  const applied = afterStatus.prepare("SELECT COUNT(*) AS n FROM sender_policy_applied").get();
  afterStatus.close();
  assert.equal(Number(applied.n), 0);
  const prefix = `mail/${await sha256Hex("sub-noor")}/`;
  assert.deepEqual(await t.s.deps.blobs.list(prefix, 100), []);
});
