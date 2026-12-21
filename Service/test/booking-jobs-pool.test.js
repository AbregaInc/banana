import { test } from "node:test";
import assert from "node:assert/strict";
import { setup, device, pushToken, DAY, HOUR, TOKEN_KEY } from "./helpers.js";
import { memoryEmail } from "../src/booking/email.js";
import { createSigner } from "../src/booking/sign.js";
import { bookingContext, bookingMinute, bookingQuarter, reconcile } from "../src/booking/jobs.js";
import { pushTo } from "../src/app.js";
import { createVault } from "../src/crypto.js";
import { GoogleError, GoogleRefused } from "../src/google.js";
import { DB_BATCH_CHUNK, MAX_GOOGLE_CONCURRENCY } from "../src/pool.js";

const BOOK = "https://book.test";
const MIN = 60 * 1000;
const signer = createSigner(TOKEN_KEY);
const delay = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

function tracker() {
  let inFlight = 0;
  let maxInFlight = 0;
  let total = 0;
  return {
    get maxInFlight() { return maxInFlight; },
    get total() { return total; },
    async run(fn) {
      inFlight++;
      total++;
      if (inFlight > maxInFlight) maxInFlight = inFlight;
      try {
        return await fn();
      } finally {
        inFlight--;
      }
    },
  };
}

async function hostSetup({ config = {} } = {}) {
  const email = memoryEmail({ log: false, enabled: true });
  const s = setup({ config: { bookUrl: BOOK, ...config }, deps: { email, pageCache: null } });
  s.email = email;
  s.google.person("code-noor", "sub-noor", "noor@plan.example", "refresh-noor", { name: "Noor Haddad" });
  const signed = await s.signIn("code-noor", device("phone-0001", { push: pushToken(1) }));
  s.session = signed.json.session;
  s.account = signed.json.account.id;
  const put = await s.call("PUT", "/v1/booking", { session: s.session, body: { handle: "noor", timeZone: "America/New_York" } });
  assert.equal(put.status, 200, JSON.stringify(put.json));
  await s.settle();
  s.work = bookingContext(s.deps, { push: (a, o) => pushTo(s.deps, a, o), signer });
  return s;
}

async function insertBooking(db, {
  id,
  manageId = `m-${id}`,
  accountId,
  typeId = "meeting",
  typeTitle = "Meeting",
  startAt,
  endAt,
  status,
  invite,
  undoUntil = null,
  guestName = "Sam Lee",
  guestEmail = "sam@plan.example",
  guestZone = "UTC",
  calendarSub = "sub-noor",
  calendarId = "primary",
  patchPending = 0,
  googlePending = 0,
  nextAt = null,
  reminded24 = 2,
  reminded1 = 2,
  createdAt,
  timedAt = createdAt,
}) {
  await db.run(
    `INSERT INTO bookings (
      id, manage_id, account_id, type_id, type_title, start_at, end_at, block_start, block_end,
      status, invite, undo_until, place_kind, guest_name, guest_email, guest_zone,
      calendar_sub, calendar_id, patch_pending, google_pending, next_at,
      reminded_24, reminded_1, created_at, timed_at, updated_at
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'in_person', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
    id, manageId, accountId, typeId, typeTitle, startAt, endAt, startAt, endAt,
    status, invite, undoUntil, guestName, guestEmail, guestZone,
    calendarSub, calendarId, patchPending, googlePending, nextAt,
    reminded24, reminded1, createdAt, timedAt, createdAt,
  );
}

async function seedMinuteWorkload(s, count) {
  const now = s.now();
  const baseStart = now + 2 * DAY;
  const events = s.google.events.get("primary-refresh-noor") ?? s.google.events.set("primary-refresh-noor", []).get("primary-refresh-noor");
  await s.db.run("UPDATE busy_snapshot SET types_json = '[]' WHERE account_id = ?", s.account);

  for (let i = 0; i < count; i++) {
    const start = baseStart + i * HOUR;
    const end = start + 30 * MIN;
    await insertBooking(s.db, {
      id: `pending-${String(i).padStart(2, "0")}`,
      accountId: s.account,
      startAt: start,
      endAt: end,
      status: "pending",
      invite: "held",
      undoUntil: now + 10 * MIN,
      nextAt: now - 1000,
      createdAt: now - 5 * MIN,
    });
  }

  for (let i = 0; i < count; i++) {
    const id = `invite-${String(i).padStart(2, "0")}`;
    const start = baseStart + (count + i) * HOUR;
    const end = start + 30 * MIN;
    events.push({
      id,
      status: "confirmed",
      start: { dateTime: new Date(start).toISOString() },
      end: { dateTime: new Date(end).toISOString() },
    });
    await insertBooking(s.db, {
      id,
      accountId: s.account,
      startAt: start,
      endAt: end,
      status: "confirmed",
      invite: "held",
      undoUntil: now - 1000,
      nextAt: now - 1000,
      createdAt: now - 5 * MIN,
    });
  }

  for (let i = 0; i < count; i++) {
    const id = `move-${String(i).padStart(2, "0")}`;
    const start = baseStart + (2 * count + i) * HOUR;
    const end = start + 30 * MIN;
    events.push({
      id,
      status: "confirmed",
      start: { dateTime: new Date(start - HOUR).toISOString() },
      end: { dateTime: new Date(end - HOUR).toISOString() },
    });
    await insertBooking(s.db, {
      id,
      accountId: s.account,
      startAt: start,
      endAt: end,
      status: "confirmed",
      invite: "sent",
      patchPending: 1,
      nextAt: now - 1000,
      createdAt: now - 5 * MIN,
    });
  }

  for (let i = 0; i < count; i++) {
    const id = `del-${String(i).padStart(2, "0")}`;
    const start = baseStart + (3 * count + i) * HOUR;
    const end = start + 30 * MIN;
    events.push({
      id,
      status: "confirmed",
      start: { dateTime: new Date(start).toISOString() },
      end: { dateTime: new Date(end).toISOString() },
    });
    await insertBooking(s.db, {
      id,
      accountId: s.account,
      startAt: start,
      endAt: end,
      status: "cancelled",
      invite: "sent",
      googlePending: 1,
      nextAt: now - 1000,
      createdAt: now - 5 * MIN,
    });
  }

  for (let i = 0; i < count; i++) {
    const id = `rem-${String(i).padStart(2, "0")}`;
    const start = now + 12 * HOUR + i * MIN;
    const end = start + 30 * MIN;
    events.push({
      id,
      status: "confirmed",
      start: { dateTime: new Date(start).toISOString() },
      end: { dateTime: new Date(end).toISOString() },
    });
    await insertBooking(s.db, {
      id,
      accountId: s.account,
      startAt: start,
      endAt: end,
      status: "confirmed",
      invite: "sent",
      reminded24: 0,
      reminded1: 0,
      createdAt: now - 2 * DAY,
      timedAt: now - 2 * DAY,
    });
  }
}

async function seedQuarterWorkload(s, { hosts, guests, grants, refusedCount = 0 }) {
  const now = s.now();
  const vault = createVault(s.deps.config.tokenKey, s.deps.random);
  const scopes = "https://www.googleapis.com/auth/calendar";

  for (let i = 0; i < hosts; i++) {
    const accountId = `host-${i}`;
    const sub = `host-sub-${i}`;
    const refresh = `refresh-host-${i}`;
    const sealed = await vault.seal(sub, refresh);
    await s.db.run("INSERT INTO accounts (id, created_at) VALUES (?, ?)", accountId, now - DAY);
    await s.db.run(
      "INSERT INTO google_links (sub, account_id, email, refresh_token, scopes, status, created_at, updated_at, checked_at) VALUES (?, ?, ?, ?, ?, 'ok', ?, ?, ?)",
      sub, accountId, `host-${i}@plan.example`, sealed, scopes, now - DAY, now - DAY, now,
    );
    await s.db.run(
      "INSERT INTO booking_handles (handle, account_id, time_zone, created_at, updated_at) VALUES (?, ?, 'UTC', ?, ?)",
      `host-${i}`, accountId, now - DAY, now - DAY,
    );
    await s.db.run(
      "INSERT INTO busy_snapshot (account_id, horizon_json, types_json, computed_at) VALUES (?, '{}', '[]', ?)",
      accountId, now - DAY,
    );
  }

  for (let i = 0; i < guests; i++) {
    const accountId = `old-guest-${i}`;
    const sub = `old-guest-sub-${i}`;
    const sealed = await vault.seal(`guest:${sub}`, `refresh-old-guest-${i}`);
    await s.db.run("INSERT INTO accounts (id, created_at, kind) VALUES (?, ?, 'guest')", accountId, now - 800 * DAY);
    await s.db.run(
      "INSERT INTO guests (account_id, email, name, last_seen_at, created_at) VALUES (?, ?, ?, ?, ?)",
      accountId, `old-guest-${i}@plan.example`, `Guest ${i}`, now - 800 * DAY, now - 800 * DAY,
    );
    await s.db.run(
      "INSERT INTO guest_grants (sub, account_id, email, refresh_token, scopes, status, checked_at, created_at, updated_at) VALUES (?, ?, ?, ?, ?, 'ok', ?, ?, ?)",
      sub, accountId, `old-guest-${i}@plan.example`, sealed, scopes, now, now - 800 * DAY, now - 800 * DAY,
    );
  }

  for (let i = 0; i < grants; i++) {
    const accountId = `grant-guest-${i}`;
    const sub = `grant-sub-${i}`;
    const refresh = `refresh-grant-${i}`;
    const sealed = await vault.seal(`guest:${sub}`, refresh);
    await s.db.run("INSERT INTO accounts (id, created_at, kind) VALUES (?, ?, 'guest')", accountId, now - 5 * DAY);
    await s.db.run(
      "INSERT INTO guests (account_id, email, name, last_seen_at, created_at) VALUES (?, ?, ?, ?, ?)",
      accountId, `grant-guest-${i}@plan.example`, `Grant ${i}`, now - DAY, now - 5 * DAY,
    );
    await s.db.run(
      "INSERT INTO guest_grants (sub, account_id, email, refresh_token, scopes, status, checked_at, created_at, updated_at) VALUES (?, ?, ?, ?, ?, 'ok', ?, ?, ?)",
      sub, accountId, `grant-guest-${i}@plan.example`, sealed, scopes, now - 2 * DAY, now - 5 * DAY, now - 5 * DAY,
    );
    if (i < refusedCount) s.google.refused.add(refresh);
  }
}

test("bookingMinute and reminders execute all five loops concurrently within MAX_GOOGLE_CONCURRENCY and preserve phase order", async () => {
  const s = await hostSetup({ config: { jobGoogleConcurrency: 20 } });
  const count = 12;
  await seedMinuteWorkload(s, count);

  const insertTracker = tracker();
  const inviteTracker = tracker();
  const moveTracker = tracker();
  const deleteTracker = tracker();
  const reminderTracker = tracker();
  const phases = [];

  const baseInsert = s.google.insertEvent.bind(s.google);
  const basePatch = s.google.patchEvent.bind(s.google);
  const baseDelete = s.google.deleteEvent.bind(s.google);
  const baseGet = s.google.getEvent.bind(s.google);

  s.google.insertEvent = async (access, calId, event, opts) => insertTracker.run(async () => {
    phases.push("complete");
    await delay(15);
    return baseInsert(access, calId, event, opts);
  });
  s.google.patchEvent = async (access, calId, id, patch, opts) => {
    const active = id.startsWith("invite-") ? inviteTracker : moveTracker;
    return active.run(async () => {
      phases.push(id.startsWith("invite-") ? "invite" : "move");
      await delay(15);
      return basePatch(access, calId, id, patch, opts);
    });
  };
  s.google.deleteEvent = async (access, calId, id, opts) => deleteTracker.run(async () => {
    phases.push("delete");
    await delay(15);
    return baseDelete(access, calId, id, opts);
  });
  s.google.getEvent = async (access, calId, id) => reminderTracker.run(async () => {
    phases.push("reminder");
    await delay(15);
    return baseGet(access, calId, id);
  });

  const out = await bookingMinute(s.work);
  assert.deepEqual(out, { completed: count, invited: count, moved: count, deleted: count, reminded: count });

  assert.ok(insertTracker.maxInFlight > 1 && insertTracker.maxInFlight <= MAX_GOOGLE_CONCURRENCY, `insert maxInFlight=${insertTracker.maxInFlight}`);
  assert.ok(inviteTracker.maxInFlight > 1 && inviteTracker.maxInFlight <= MAX_GOOGLE_CONCURRENCY, `invite maxInFlight=${inviteTracker.maxInFlight}`);
  assert.ok(moveTracker.maxInFlight > 1 && moveTracker.maxInFlight <= MAX_GOOGLE_CONCURRENCY, `move maxInFlight=${moveTracker.maxInFlight}`);
  assert.ok(deleteTracker.maxInFlight > 1 && deleteTracker.maxInFlight <= MAX_GOOGLE_CONCURRENCY, `delete maxInFlight=${deleteTracker.maxInFlight}`);
  assert.ok(reminderTracker.maxInFlight > 1 && reminderTracker.maxInFlight <= MAX_GOOGLE_CONCURRENCY, `reminder maxInFlight=${reminderTracker.maxInFlight}`);

  const order = ["complete", "invite", "move", "delete", "reminder"];
  let maxSeen = 0;
  for (const p of phases) {
    const idx = order.indexOf(p);
    assert.ok(idx >= maxSeen, `phase ${p} appeared after ${order[maxSeen]}`);
    maxSeen = idx;
  }
});

test("reconcile runs drifted checks concurrently and loads the host record at most once", async () => {
  const s = await hostSetup({ config: { jobGoogleConcurrency: 20 } });
  const now = s.now();
  const baseStart = now + 2 * DAY;
  const events = s.google.events.get("primary-refresh-noor") ?? s.google.events.set("primary-refresh-noor", []).get("primary-refresh-noor");
  const horizonBusy = [];

  for (let i = 0; i < 12; i++) {
    const id = `rec-${String(i).padStart(2, "0")}`;
    const start = baseStart + i * HOUR;
    const end = start + 30 * MIN;
    await insertBooking(s.db, {
      id,
      accountId: s.account,
      startAt: start,
      endAt: end,
      status: "confirmed",
      invite: "sent",
      createdAt: now - DAY,
    });
    if (i < 2) {
      horizonBusy.push([start, end, id]);
      events.push({ id, status: "confirmed", start: { dateTime: new Date(start).toISOString() }, end: { dateTime: new Date(end).toISOString() } });
    } else {
      events.push({ id, status: "cancelled", start: { dateTime: new Date(start).toISOString() }, end: { dateTime: new Date(end).toISOString() } });
    }
  }

  const horizon = {
    from: now,
    to: now + 10 * DAY,
    busy: horizonBusy,
    calendars: [{ sub: "sub-noor", id: "primary", primary: true, tz: "UTC" }],
  };

  let hostReads = 0;
  const baseFirst = s.deps.db.first.bind(s.deps.db);
  s.deps.db.first = async (sql, ...params) => {
    if (sql.includes("FROM booking_handles h JOIN accounts a")) hostReads++;
    return baseFirst(sql, ...params);
  };

  const getTracker = tracker();
  const baseGet = s.google.getEvent.bind(s.google);
  s.google.getEvent = async (access, calId, id) => getTracker.run(async () => {
    await delay(15);
    return baseGet(access, calId, id);
  });

  const told = await reconcile(s.work, s.account, horizon);
  assert.equal(told, 10);
  assert.equal(hostReads, 1);
  assert.ok(getTracker.maxInFlight > 1 && getTracker.maxInFlight <= MAX_GOOGLE_CONCURRENCY, `getTracker maxInFlight=${getTracker.maxInFlight}`);

  hostReads = 0;
  const toldAgain = await reconcile(s.work, s.account, horizon);
  assert.equal(toldAgain, 0);
  assert.equal(hostReads, 0);
});

test("bookingQuarter pools stale hosts, stale guests, and stale guest_grants and batches guest_grants D1 writes", async () => {
  const email = memoryEmail({ log: false, enabled: true });
  const s = setup({ config: { bookUrl: BOOK, jobGoogleConcurrency: 20 }, deps: { email, pageCache: null } });
  const work = bookingContext(s.deps, { push: (a, o) => pushTo(s.deps, a, o), signer });
  const now = s.now();

  const hostCount = 12;
  const guestCount = 12;
  const grantCount = 65;
  const refusedCount = 10;
  await seedQuarterWorkload(s, { hosts: hostCount, guests: guestCount, grants: grantCount, refusedCount });

  const hostTracker = tracker();
  const guestTracker = tracker();
  const grantTracker = tracker();

  const baseCalList = s.google.calendarList.bind(s.google);
  const baseRevoke = s.google.revoke.bind(s.google);
  const baseRefresh = s.google.refresh.bind(s.google);

  s.google.calendarList = async (access) => hostTracker.run(async () => {
    await delay(15);
    return baseCalList(access);
  });
  s.google.revoke = async (token) => guestTracker.run(async () => {
    await delay(15);
    return baseRevoke(token);
  });
  s.google.refresh = async (token) => {
    if (token.startsWith("refresh-grant-")) {
      return grantTracker.run(async () => {
        await delay(15);
        return baseRefresh(token);
      });
    }
    return baseRefresh(token);
  };

  let singleGrantUpdates = 0;
  const grantBatchSizes = [];
  const baseRun = s.deps.db.run.bind(s.deps.db);
  const baseBatch = s.deps.db.batch.bind(s.deps.db);
  s.deps.db.run = async (sql, ...params) => {
    if (sql.includes("UPDATE guest_grants")) singleGrantUpdates++;
    return baseRun(sql, ...params);
  };
  s.deps.db.batch = async (list) => {
    if (list.length && list[0].sql.includes("UPDATE guest_grants")) {
      grantBatchSizes.push(list.length);
    }
    return baseBatch(list);
  };

  const out = await bookingQuarter(work);
  assert.deepEqual(out, { rebuilt: hostCount, told: 0, swept: 0, guests: guestCount, checked: grantCount - refusedCount });

  assert.ok(hostTracker.maxInFlight > 1 && hostTracker.maxInFlight <= MAX_GOOGLE_CONCURRENCY, `hostTracker maxInFlight=${hostTracker.maxInFlight}`);
  assert.ok(guestTracker.maxInFlight > 1 && guestTracker.maxInFlight <= MAX_GOOGLE_CONCURRENCY, `guestTracker maxInFlight=${guestTracker.maxInFlight}`);
  assert.ok(grantTracker.maxInFlight > 1 && grantTracker.maxInFlight <= MAX_GOOGLE_CONCURRENCY, `grantTracker maxInFlight=${grantTracker.maxInFlight}`);

  assert.equal(singleGrantUpdates, 0);
  assert.deepEqual(grantBatchSizes, [DB_BATCH_CHUNK, grantCount - DB_BATCH_CHUNK]);
  assert.equal((await s.db.first("SELECT COUNT(*) AS n FROM guest_grants WHERE checked_at = ?", now)).n, grantCount - refusedCount);
  assert.equal((await s.db.first("SELECT COUNT(*) AS n FROM guest_grants WHERE status = 'refused' AND refresh_token IS NULL")).n, refusedCount);
});

test("bookingMinute, reminders, reconcile, and bookingQuarter isolate per-item failures", async () => {
  const s = await hostSetup();
  await seedMinuteWorkload(s, 4);

  const baseInsert = s.google.insertEvent.bind(s.google);
  const basePatch = s.google.patchEvent.bind(s.google);
  const baseDelete = s.google.deleteEvent.bind(s.google);
  const baseSend = s.email.send.bind(s.email);

  s.google.insertEvent = async (access, calId, event, opts) => {
    await delay(5);
    if (event.id === "pending-01") throw new GoogleError("insert 500", 500);
    return baseInsert(access, calId, event, opts);
  };
  s.google.patchEvent = async (access, calId, id, patch, opts) => {
    await delay(5);
    if (id === "invite-01" || id === "move-01") throw new GoogleError("patch 503", 503);
    return basePatch(access, calId, id, patch, opts);
  };
  s.google.deleteEvent = async (access, calId, id, opts) => {
    await delay(5);
    if (id === "del-01") throw new GoogleError("delete 500", 500);
    return baseDelete(access, calId, id, opts);
  };
  let failedReminderOnce = false;
  s.email.send = async (msg) => {
    await delay(5);
    if (!failedReminderOnce && msg.kind === "reminder24") {
      failedReminderOnce = true;
      throw new Error("email transport failure");
    }
    return baseSend(msg);
  };

  const minuteOut = await bookingMinute(s.work);
  assert.deepEqual(minuteOut, { completed: 3, invited: 3, moved: 3, deleted: 3, reminded: 3 });

  const now = s.now();
  const baseStart = now + 5 * DAY;
  const events = s.google.events.get("primary-refresh-noor");
  for (let i = 0; i < 4; i++) {
    const id = `iso-rec-${i}`;
    const start = baseStart + i * HOUR;
    const end = start + 30 * MIN;
    await insertBooking(s.db, { id, accountId: s.account, startAt: start, endAt: end, status: "confirmed", invite: "sent", createdAt: now - DAY });
    events.push({ id, status: "cancelled", start: { dateTime: new Date(start).toISOString() }, end: { dateTime: new Date(end).toISOString() } });
  }
  let failedCancelOnce = false;
  s.email.send = async (msg) => {
    await delay(5);
    if (!failedCancelOnce && msg.kind === "cancelled") {
      failedCancelOnce = true;
      throw new Error("cancel email failed");
    }
    return baseSend(msg);
  };
  const told = await reconcile(s.work, s.account, {
    from: now,
    to: now + 10 * DAY,
    busy: [],
    calendars: [{ sub: "sub-noor", id: "primary", primary: true, tz: "UTC" }],
  });
  assert.equal(told, 3);

  const q = setup({ config: { bookUrl: BOOK }, deps: { email: memoryEmail({ log: false, enabled: true }), pageCache: null } });
  const qWork = bookingContext(q.deps, { push: (a, o) => pushTo(q.deps, a, o), signer });
  await seedQuarterWorkload(q, { hosts: 4, guests: 4, grants: 5, refusedCount: 1 });

  const baseSpacesGet = q.deps.spaces.get.bind(q.deps.spaces);
  q.deps.spaces.get = (id) => {
    if (id.includes("host-1")) throw new Error("space unavailable");
    return baseSpacesGet(id);
  };
  const baseBatch = q.deps.db.batch.bind(q.deps.db);
  q.deps.db.batch = async (list) => {
    if (list.some((st) => st.params?.includes("old-guest-1"))) throw new Error("guest delete boom");
    return baseBatch(list);
  };
  const baseRefresh = q.google.refresh.bind(q.google);
  q.google.refresh = async (token) => {
    await delay(5);
    if (token === "refresh-grant-2") throw new GoogleError("grant 503", 503);
    return baseRefresh(token);
  };

  const quarterOut = await bookingQuarter(qWork);
  assert.deepEqual(quarterOut, { rebuilt: 3, told: 0, swept: 0, guests: 3, checked: 3 });
  assert.equal((await q.db.first("SELECT status FROM guest_grants WHERE sub = 'grant-sub-0'")).status, "refused");
  assert.equal((await q.db.first("SELECT status FROM guest_grants WHERE sub = 'grant-sub-2'")).status, "ok");
});

test("pooled bookingMinute and bookingQuarter achieve multi-fold wall-clock speedup over serial concurrency", async () => {
  async function runMinuteBench(concurrency) {
    const s = await hostSetup({ config: { jobGoogleConcurrency: concurrency } });
    await seedMinuteWorkload(s, 12);
    const baseInsert = s.google.insertEvent.bind(s.google);
    const basePatch = s.google.patchEvent.bind(s.google);
    const baseDelete = s.google.deleteEvent.bind(s.google);
    const baseGet = s.google.getEvent.bind(s.google);
    s.google.insertEvent = async (...args) => { await delay(15); return baseInsert(...args); };
    s.google.patchEvent = async (...args) => { await delay(15); return basePatch(...args); };
    s.google.deleteEvent = async (...args) => { await delay(15); return baseDelete(...args); };
    s.google.getEvent = async (...args) => { await delay(15); return baseGet(...args); };
    const start = performance.now();
    const out = await bookingMinute(s.work);
    return { elapsed: performance.now() - start, out };
  }

  const serialMinute = await runMinuteBench(1);
  const pooledMinute = await runMinuteBench(MAX_GOOGLE_CONCURRENCY);
  assert.deepEqual(pooledMinute.out, serialMinute.out);
  assert.ok(
    serialMinute.elapsed / pooledMinute.elapsed >= 2.5,
    `expected >=2.5x bookingMinute speedup, got serial=${serialMinute.elapsed.toFixed(1)}ms pooled=${pooledMinute.elapsed.toFixed(1)}ms`,
  );

  async function runQuarterBench(concurrency) {
    const s = setup({ config: { bookUrl: BOOK, jobGoogleConcurrency: concurrency }, deps: { email: memoryEmail({ log: false, enabled: true }), pageCache: null } });
    const work = bookingContext(s.deps, { push: (a, o) => pushTo(s.deps, a, o), signer });
    await seedQuarterWorkload(s, { hosts: 6, guests: 12, grants: 24, refusedCount: 4 });
    const baseCalList = s.google.calendarList.bind(s.google);
    const baseListEvents = s.google.listEvents.bind(s.google);
    const baseRevoke = s.google.revoke.bind(s.google);
    const baseRefresh = s.google.refresh.bind(s.google);
    s.google.calendarList = async (...args) => { await delay(30); return baseCalList(...args); };
    s.google.listEvents = async (...args) => { await delay(30); return baseListEvents(...args); };
    s.google.revoke = async (...args) => { await delay(30); return baseRevoke(...args); };
    s.google.refresh = async (token) => {
      if (token.startsWith("refresh-grant-")) await delay(30);
      return baseRefresh(token);
    };
    const start = performance.now();
    const out = await bookingQuarter(work);
    return { elapsed: performance.now() - start, out };
  }

  const serialQuarter = await runQuarterBench(1);
  const pooledQuarter = await runQuarterBench(MAX_GOOGLE_CONCURRENCY);
  assert.deepEqual(pooledQuarter.out, serialQuarter.out);
  assert.ok(
    serialQuarter.elapsed / pooledQuarter.elapsed >= 2.5,
    `expected >=2.5x bookingQuarter speedup, got serial=${serialQuarter.elapsed.toFixed(1)}ms pooled=${pooledQuarter.elapsed.toFixed(1)}ms`,
  );
});

test("bookingQuarter bounds calendar reads across hosts with multiple calendars", async () => {
  const s = setup({ config: { bookUrl: BOOK, jobGoogleConcurrency: 2 } });
  const work = bookingContext(s.deps, { push: (a, o) => pushTo(s.deps, a, o), signer });
  await seedQuarterWorkload(s, { hosts: 4, guests: 0, grants: 0 });
  const reads = tracker();
  s.google.calendarList = async (access) => ["a", "b", "c"].map((id) => ({
    id, summary: id, timeZone: "UTC", dataOwner: access.slice("access-refresh-".length) + "@plan.example",
  }));
  s.google.listEvents = () => reads.run(async () => {
    await delay(10);
    return { events: [] };
  });
  assert.equal((await bookingQuarter(work)).rebuilt, 4);
  assert.equal(reads.total, 12);
  assert.equal(reads.maxInFlight, 2);
});

test("batched results cannot change a newer guest grant and writes use the subject index", async () => {
  const s = setup({ config: { bookUrl: BOOK } });
  const work = bookingContext(s.deps, { push: (a, o) => pushTo(s.deps, a, o), signer });
  await seedQuarterWorkload(s, { hosts: 0, guests: 0, grants: 2, refusedCount: 1 });
  const batch = s.deps.db.batch.bind(s.deps.db);
  let updates = 0;
  s.deps.db.batch = async (list) => {
    for (const { sql, params } of list) {
      if (!sql.startsWith("UPDATE guest_grants")) continue;
      const plan = await s.db.all("EXPLAIN QUERY PLAN " + sql, ...params);
      assert.match(plan.map((row) => row.detail).join(" "), /SEARCH guest_grants USING INDEX .*sub=/);
      updates++;
    }
    if (updates) await s.db.run("UPDATE guest_grants SET refresh_token = ?, checked_at = 1", "replacement");
    return batch(list);
  };
  const out = await bookingQuarter(work);
  assert.equal(updates, 2);
  assert.equal(out.checked, 0);
  assert.equal((await s.db.first("SELECT COUNT(*) AS n FROM guest_grants WHERE status = 'ok' AND refresh_token = 'replacement' AND checked_at = 1")).n, 2);
});
