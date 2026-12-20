import { test } from "node:test";
import assert from "node:assert/strict";
import { setup, device, DAY } from "./helpers.js";
import { runJob } from "../src/job.js";
import { reconcile, forget } from "../src/calendar.js";
import { createVault } from "../src/crypto.js";
import { GoogleError, GoogleRefused } from "../src/google.js";
import {
  batchInChunks,
  clampConcurrency,
  DB_BATCH_CHUNK,
  MAX_GOOGLE_CONCURRENCY,
  runPool,
} from "../src/pool.js";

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

test("runPool enforces concurrency bounds, supports iterables, and settles in-flight work on error", async () => {
  const empty = [];
  await runPool([], 6, async (x) => empty.push(x));
  assert.deepEqual(empty, []);

  const t = tracker();
  const seen = [];
  const items = new Set(Array.from({ length: 14 }, (_, i) => i));
  await runPool(items, 4, async (item) => {
    await t.run(async () => {
      await delay(15);
      seen.push(item);
    });
  });
  assert.equal(seen.length, 14);
  assert.equal(t.maxInFlight, 4);

  let active = 0;
  let started = 0;
  await assert.rejects(
    runPool(Array.from({ length: 10 }, (_, i) => i), 3, async (item) => {
      started++;
      active++;
      try {
        await delay(item === 1 ? 5 : 25);
        if (item === 1) throw new Error("boom");
      } finally {
        active--;
      }
    }),
    /boom/,
  );
  assert.equal(active, 0);
  assert.ok(started < 10);

  assert.equal(clampConcurrency(undefined, 6, MAX_GOOGLE_CONCURRENCY), 6);
  assert.equal(clampConcurrency(3, 6, MAX_GOOGLE_CONCURRENCY), 3);
  assert.equal(clampConcurrency(25, 6, MAX_GOOGLE_CONCURRENCY), 6);
  assert.equal(clampConcurrency(0, 6, MAX_GOOGLE_CONCURRENCY), 6);

  const chunks = [];
  const fakeDb = { async batch(list) { chunks.push(list.length); return list.map(() => ({ changes: 1 })); } };
  await batchInChunks(fakeDb, [], 50);
  assert.deepEqual(chunks, []);
  await batchInChunks(fakeDb, Array.from({ length: 120 }, (_, i) => ({ sql: "SELECT ?", params: [i] })), 50);
  assert.deepEqual(chunks, [50, 50, 20]);
});

test("runJob executes all four loops concurrently within bounds and batches stale google_links writes", async () => {
  const s = setup({ config: { mailPushTopic: "projects/test/topics/mail", jobGoogleConcurrency: 20 } });
  const vault = createVault(s.deps.config.tokenKey, s.deps.random);
  const now = s.now();

  const dueWatchAccounts = 12;
  const staleLinkCount = 65;
  for (let i = 0; i < staleLinkCount; i++) {
    const accountId = `acc-${i}`;
    const sub = `sub-${i}`;
    const sealed = await vault.seal(sub, `refresh-${sub}`);
    await s.db.run("INSERT INTO accounts (id, created_at) VALUES (?, ?)", accountId, now);
    await s.db.run(
      "INSERT INTO google_links (sub, account_id, email, refresh_token, scopes, status, created_at, updated_at, checked_at) VALUES (?, ?, ?, ?, '', 'ok', ?, ?, ?)",
      sub, accountId, `user-${i}@plan.example`, sealed, now, now, now - 2 * DAY,
    );
    if (i < dueWatchAccounts) {
      const isFailed = i === 0;
      await s.db.run(
        `INSERT INTO watches (channel_id, account_id, google_sub, calendar_id, resource_id, secret, expires_at, status, failures, retry_at, created_at, managed_by)
         VALUES (?, ?, ?, 'primary', ?, 'sec', ?, ?, ?, NULL, ?, 'service')`,
        `ch-${i}`, accountId, sub, isFailed ? null : `res-${i}`, isFailed ? null : now + 1000, isFailed ? "failed" : "live", isFailed ? 1 : 0, now - 6 * DAY,
      );
    }
    if (i < 16) {
      await s.db.run(
        "INSERT INTO mail_mailboxes (google_sub, account_id, created_at, read_at, wake_at, watch_expires_at) VALUES (?, ?, ?, ?, NULL, ?)",
        sub, accountId, now, now - 1000, i < 12 ? now + 1000 : now + 5 * DAY,
      );
    } else if (i < 32) {
      await s.db.run(
        "INSERT INTO mail_mailboxes (google_sub, account_id, created_at, read_at, wake_at, watch_expires_at) VALUES (?, ?, ?, NULL, ?, ?)",
        sub, accountId, now, now + 5000, now + 5 * DAY,
      );
    }
  }

  const calGoogle = tracker();
  const staleRefresh = tracker();
  const mailboxArm = tracker();
  const mailboxWatch = tracker();

  let watchPhaseDone = false;
  let watchCallsSeen = 0;

  const baseRefresh = s.google.refresh.bind(s.google);
  const baseWatch = s.google.watch.bind(s.google);
  const baseStop = s.google.stop.bind(s.google);

  s.google.refresh = async (token) => {
    const activeTracker = watchPhaseDone ? staleRefresh : calGoogle;
    return activeTracker.run(async () => {
      await delay(15);
      return baseRefresh(token);
    });
  };
  s.google.watch = async (access, calendarId, options) => {
    return calGoogle.run(async () => {
      await delay(15);
      watchCallsSeen++;
      if (watchCallsSeen === dueWatchAccounts) watchPhaseDone = true;
      return baseWatch(access, calendarId, options);
    });
  };
  s.google.stop = async (access, channel) => {
    return calGoogle.run(async () => {
      await delay(15);
      return baseStop(access, channel);
    });
  };

  const armedSubs = [];
  const watchedSubs = [];
  s.deps.mailboxes = {
    get(sub) {
      return {
        async arm(at) {
          return mailboxArm.run(async () => {
            await delay(15);
            armedSubs.push({ sub, at });
          });
        },
        async watch() {
          return mailboxWatch.run(async () => {
            await delay(15);
            watchedSubs.push(sub);
            return now + 7 * DAY;
          });
        },
      };
    },
  };

  let singleCheckedRuns = 0;
  const checkedBatchSizes = [];
  const baseRun = s.deps.db.run.bind(s.deps.db);
  const baseBatch = s.deps.db.batch.bind(s.deps.db);
  s.deps.db.run = async (sql, ...params) => {
    if (sql.includes("UPDATE google_links SET checked_at")) singleCheckedRuns++;
    return baseRun(sql, ...params);
  };
  s.deps.db.batch = async (list) => {
    if (list.length && list[0].sql.includes("UPDATE google_links SET checked_at")) {
      checkedBatchSizes.push(list.length);
    }
    return baseBatch(list);
  };

  const result = await runJob(s.deps);

  assert.equal(result.renewed, dueWatchAccounts - 1);
  assert.equal(result.retried, 1);
  assert.equal(result.failed, 0);
  assert.equal(result.refused, 0);
  assert.equal(result.checked, staleLinkCount);
  assert.equal(result.mailboxes, 32);
  assert.deepEqual(result.mailWatches, { due: 12, renewed: 12 });
  assert.equal(result.mailboxesFailed, undefined);
  assert.equal(result.mailWatchesFailed, undefined);

  assert.ok(calGoogle.maxInFlight > 1 && calGoogle.maxInFlight <= MAX_GOOGLE_CONCURRENCY, `calGoogle maxInFlight=${calGoogle.maxInFlight}`);
  assert.ok(staleRefresh.maxInFlight > 1 && staleRefresh.maxInFlight <= MAX_GOOGLE_CONCURRENCY, `staleRefresh maxInFlight=${staleRefresh.maxInFlight}`);
  assert.ok(mailboxArm.maxInFlight > 1 && mailboxArm.maxInFlight <= 8, `mailboxArm maxInFlight=${mailboxArm.maxInFlight}`);
  assert.ok(mailboxWatch.maxInFlight > 1 && mailboxWatch.maxInFlight <= MAX_GOOGLE_CONCURRENCY, `mailboxWatch maxInFlight=${mailboxWatch.maxInFlight}`);

  assert.equal(singleCheckedRuns, 0);
  assert.deepEqual(checkedBatchSizes, [DB_BATCH_CHUNK, staleLinkCount - DB_BATCH_CHUNK]);
  assert.equal((await s.db.first("SELECT COUNT(*) AS n FROM google_links WHERE checked_at = ?", now)).n, staleLinkCount);
  assert.equal(armedSubs.length, 32);
  assert.equal(watchedSubs.length, 12);
});

test("runJob isolates per-account, per-watch, and per-mailbox failures across all four loops", async () => {
  const s = setup({ config: { mailPushTopic: "projects/test/topics/mail" } });
  const vault = createVault(s.deps.config.tokenKey, s.deps.random);
  const now = s.now();

  for (let i = 0; i < 6; i++) {
    const accountId = `acc-${i}`;
    const sub = `sub-${i}`;
    const sealed = await vault.seal(sub, `refresh-${sub}`);
    await s.db.run("INSERT INTO accounts (id, created_at) VALUES (?, ?)", accountId, now);
    await s.db.run(
      "INSERT INTO google_links (sub, account_id, email, refresh_token, scopes, status, created_at, updated_at, checked_at) VALUES (?, ?, ?, ?, '', 'ok', ?, ?, ?)",
      sub, accountId, `user-${i}@plan.example`, sealed, now, now, now - 2 * DAY,
    );
    if (i < 4) {
      await s.db.run(
        `INSERT INTO watches (channel_id, account_id, google_sub, calendar_id, resource_id, secret, expires_at, status, failures, retry_at, created_at, managed_by)
         VALUES (?, ?, ?, ?, ?, 'sec', ?, 'live', 0, NULL, ?, 'service')`,
        `ch-${i}`, accountId, sub, `cal-${i}`, `res-${i}`, now + 1000, now - 6 * DAY,
      );
    }
    await s.db.run(
      "INSERT INTO mail_mailboxes (google_sub, account_id, created_at, read_at, wake_at, watch_expires_at) VALUES (?, ?, ?, ?, ?, ?)",
      sub, accountId, now, i < 3 ? now - 1000 : null, i >= 3 ? now + 5000 : null, now + 1000,
    );
  }

  s.google.refused.add("refresh-sub-0");
  s.google.refused.add("refresh-sub-4");

  const baseRefresh = s.google.refresh.bind(s.google);
  const baseWatch = s.google.watch.bind(s.google);
  s.google.refresh = async (token) => {
    await delay(10);
    if (token === "refresh-sub-1") throw new GoogleError("token 503", 503);
    return baseRefresh(token);
  };
  s.google.watch = async (access, calendarId, options) => {
    await delay(10);
    if (calendarId === "cal-2") throw new GoogleError("watch 500", 500);
    return baseWatch(access, calendarId, options);
  };

  const armed = [];
  const watched = [];
  s.deps.mailboxes = {
    get(sub) {
      return {
        async arm() {
          await delay(10);
          if (sub === "sub-1" || sub === "sub-4") throw new Error("do arm failed");
          armed.push(sub);
        },
        async watch() {
          await delay(10);
          if (sub === "sub-2") throw new Error("do watch failed");
          if (sub === "sub-3") return null;
          watched.push(sub);
          return now + 7 * DAY;
        },
      };
    },
  };

  const result = await runJob(s.deps);

  assert.equal(result.renewed, 1);
  assert.equal(result.retried, 0);
  assert.equal(result.failed, 2);
  assert.equal(result.refused, 2);
  assert.equal(result.checked, 3);
  assert.equal(result.mailboxes, 4);
  assert.equal(result.mailboxesFailed, true);
  assert.deepEqual(result.mailWatches, { due: 6, renewed: 4 });
  assert.equal(result.mailWatchesFailed, true);

  assert.equal((await s.db.first("SELECT status FROM google_links WHERE sub = 'sub-0'")).status, "refused");
  assert.equal((await s.db.first("SELECT status FROM google_links WHERE sub = 'sub-4'")).status, "refused");
  assert.equal((await s.db.first("SELECT failures FROM watches WHERE channel_id = 'ch-1'")).failures, 1);
  assert.equal((await s.db.first("SELECT failures FROM watches WHERE channel_id = 'ch-2'")).failures, 1);
  assert.equal(armed.length, 4);
  assert.equal(watched.length, 4);
});

test("reconcile and forget run stopWatch and addWatch concurrently and batch watch deletions", async () => {
  const s = setup({ config: { jobGoogleConcurrency: 12 } });
  s.google.person("c1", "sub-noor", "noor@plan.example");
  await s.signIn("c1", device("phone-0001"));
  const link = await s.db.first("SELECT * FROM google_links WHERE sub = 'sub-noor'");
  const vault = createVault(s.deps.config.tokenKey, s.deps.random);

  const addTracker = tracker();
  const stopTracker = tracker();
  const baseWatch = s.google.watch.bind(s.google);
  const baseStop = s.google.stop.bind(s.google);
  s.google.watch = async (access, calendarId, options) => addTracker.run(async () => {
    await delay(15);
    return baseWatch(access, calendarId, options);
  });
  s.google.stop = async (access, channel) => stopTracker.run(async () => {
    await delay(15);
    return baseStop(access, channel);
  });

  const ids = Array.from({ length: 12 }, (_, i) => `cal-${i}`);
  await reconcile(s.deps, vault, link, ids);
  assert.equal(await s.count("watches"), 12);
  assert.ok(addTracker.maxInFlight > 1 && addTracker.maxInFlight <= MAX_GOOGLE_CONCURRENCY, `add maxInFlight=${addTracker.maxInFlight}`);

  let singleWatchDeletes = 0;
  const deleteBatchSizes = [];
  const baseRun = s.deps.db.run.bind(s.deps.db);
  const baseBatch = s.deps.db.batch.bind(s.deps.db);
  s.deps.db.run = async (sql, ...params) => {
    if (sql.includes("DELETE FROM watches WHERE channel_id")) singleWatchDeletes++;
    return baseRun(sql, ...params);
  };
  s.deps.db.batch = async (list) => {
    if (list.length && list[0].sql.includes("DELETE FROM watches WHERE channel_id")) {
      deleteBatchSizes.push(list.length);
    }
    return baseBatch(list);
  };

  await reconcile(s.deps, vault, link, []);
  assert.equal(await s.count("watches"), 0);
  assert.equal(singleWatchDeletes, 0);
  assert.deepEqual(deleteBatchSizes, [12]);
  assert.ok(stopTracker.maxInFlight > 1 && stopTracker.maxInFlight <= MAX_GOOGLE_CONCURRENCY, `stop maxInFlight=${stopTracker.maxInFlight}`);

  await reconcile(s.deps, vault, link, ids);
  assert.equal(await s.count("watches"), 12);

  const forgetTracker = tracker();
  s.google.stop = async (access, channel) => forgetTracker.run(async () => {
    await delay(15);
    return baseStop(access, channel);
  });
  await forget(s.deps, vault, link);
  assert.ok(forgetTracker.maxInFlight > 1 && forgetTracker.maxInFlight <= MAX_GOOGLE_CONCURRENCY, `forget maxInFlight=${forgetTracker.maxInFlight}`);
  assert.equal(s.google.calls.revoke.length, 1);
});
