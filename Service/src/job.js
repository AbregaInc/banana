import { GoogleRefused } from "./google.js";
import { createVault } from "./crypto.js";
import { accessToken, addWatch, forgetUnwatched, postpone, stopWatch } from "./calendar.js";
import {sweepMailParts} from "./mail-uploads.js";
import { KEEP as KEEP_DIAGNOSTICS } from "./diagnostics.js";
import { forgetOldReports } from "./reports.js";
import { forgetShares } from "./anonymous-shares.js";
import { forgetOldOperations } from "./provider-operation.js";
import { sweepSenderImages } from "./sender-images.js";
import { SESSION_PROOF, WEB_HANDOFF_LIFE, WEB_SESSION_LIFE } from "./sessions.js";
import {
  batchInChunks,
  clampConcurrency,
  DB_BATCH_CHUNK,
  DEFAULT_GOOGLE_CONCURRENCY,
  DEFAULT_MAILBOX_ARM_CONCURRENCY,
  MAX_GOOGLE_CONCURRENCY,
  runPool,
} from "./pool.js";

const RENEW_BEFORE = 24 * 60 * 60 * 1000;
const MAIL_WATCH_RENEW_BEFORE = 24 * 60 * 60 * 1000;
const CHECK_EVERY = 24 * 60 * 60 * 1000;
const CHECKS_PER_RUN = 200;
const STALE_DEVICE = 30 * 24 * 60 * 60 * 1000;
const KEEP_COUNTS = 400 * 24 * 60 * 60 * 1000;
const KEEP_ENDED_SESSIONS = 30 * 24 * 60 * 60 * 1000;
export const EXPIRED_WEB_SESSIONS =
  "DELETE FROM sessions WHERE (kind = 'web' AND created_at < ?) OR (kind = 'web-handoff' AND created_at < ?)";
export const STALE_GOOGLE_LINKS_SQL = `SELECT sub, account_id, refresh_token, status FROM google_links
  WHERE status = 'ok' AND refresh_token IS NOT NULL AND COALESCE(checked_at, 0) < ? ORDER BY COALESCE(checked_at, 0), sub LIMIT ?`;
export const ACTIVE_MAILBOXES_SQL = "SELECT google_sub FROM mail_mailboxes WHERE read_at > ? ORDER BY read_at DESC LIMIT 500";
export const DUE_MAIL_WATCHES_SQL = `SELECT google_sub FROM mail_mailboxes WHERE COALESCE(watch_expires_at, 0) < ?
  ORDER BY COALESCE(watch_expires_at, 0), google_sub LIMIT ?`;
const MOST_RENEWALS_PER_RUN = 200;

export async function runJob(deps) {
  const vault = createVault(deps.config.tokenKey, deps.random);
  const t = deps.now();
  const googleConcurrency = clampConcurrency(deps.config?.jobGoogleConcurrency, DEFAULT_GOOGLE_CONCURRENCY, MAX_GOOGLE_CONCURRENCY);
  const armConcurrency = clampConcurrency(deps.config?.jobMailboxArmConcurrency, DEFAULT_MAILBOX_ARM_CONCURRENCY);
  const due = await deps.db.all(
    `SELECT w.*, g.refresh_token AS link_refresh_token, g.status AS link_status, g.account_id AS link_account_id
     FROM watches w JOIN google_links g ON g.sub = w.google_sub
     WHERE g.status = 'ok' AND w.managed_by = 'service' AND (w.retry_at IS NULL OR w.retry_at <= ?)
       AND ((w.status = 'live' AND w.expires_at < ?) OR w.status = 'failed')
     ORDER BY COALESCE(w.retry_at, w.expires_at), w.channel_id LIMIT ?`, t, t + RENEW_BEFORE, MOST_RENEWALS_PER_RUN);

  const result = { renewed: 0, retried: 0, failed: 0, refused: 0 };
  const bySub = new Map();
  for (const row of due) (bySub.get(row.google_sub) ?? bySub.set(row.google_sub, []).get(row.google_sub)).push(row);

  await runPool(bySub, googleConcurrency, async ([sub, rows]) => {
    const link = { sub, account_id: rows[0].link_account_id, refresh_token: rows[0].link_refresh_token, status: rows[0].link_status };
    let access;
    try { access = await accessToken(deps, vault, link); }
    catch (error) {
      if (error instanceof GoogleRefused) { result.refused++; return; }
      for (const row of rows) { await postpone(deps, row); result.failed++; }
      return;
    }
    for (const row of rows) {
      try {
        await addWatch(deps, link, row.calendar_id, access, row.channel_id);
        await stopWatch(deps, access, row);
        if (row.status === "live") result.renewed++; else result.retried++;
      } catch (error) {
        console.log(`job: watch failed (${error.status ?? error.name})`);
        await postpone(deps, row);
        result.failed++;
      }
    }
  });
  await deps.db.run(
    `DELETE FROM sessions WHERE kind = 'person' AND (ended_at < ? OR (COALESCE(proven_at, created_at) < ?
       AND NOT EXISTS (SELECT 1 FROM google_links g WHERE g.sub = sessions.google_sub AND g.account_id = sessions.account_id AND g.refresh_token IS NOT NULL)))`,
    t - KEEP_ENDED_SESSIONS, t - SESSION_PROOF - KEEP_ENDED_SESSIONS);
  await deps.db.run("DELETE FROM sessions WHERE (kind='web' AND created_at<?) OR (kind='web-handoff' AND created_at<=?)", t-SESSION_PROOF,t-60_000);
  await deps.db.run("DELETE FROM sessions WHERE token_hash IN (SELECT token_hash FROM retired_legacy_sessions WHERE at<? LIMIT 500)",t-KEEP_ENDED_SESSIONS);
  await deps.db.run("DELETE FROM deleted_sessions WHERE deleted_at < ?", t - KEEP_ENDED_SESSIONS);
  await deps.db.run(EXPIRED_WEB_SESSIONS, t - WEB_SESSION_LIFE, t - WEB_HANDOFF_LIFE);
  result.checked = 0;
  const stale = await deps.db.all(STALE_GOOGLE_LINKS_SQL, t - CHECK_EVERY, CHECKS_PER_RUN);
  const checkedSubs = [];
  await runPool(stale, googleConcurrency, async (link) => {
    try {
      await accessToken(deps, vault, link);
      checkedSubs.push(link.sub);
    } catch (error) {
      if (error instanceof GoogleRefused) result.refused++;
    }
  });
  await batchInChunks(
    deps.db,
    checkedSubs.map((sub) => ({ sql: "UPDATE google_links SET checked_at = ? WHERE sub = ?", params: [t, sub] })),
    DB_BATCH_CHUNK,
  );
  result.checked = checkedSubs.length;
  await deps.db.run(
    "DELETE FROM watches WHERE managed_by = 'device' AND ((status = 'live' AND expires_at < ?) OR (status = 'pending' AND created_at < ?))",
    t, t - RENEW_BEFORE);
  await deps.db.batch(forgetUnwatched());
  await deps.db.run("DELETE FROM devices WHERE push_token IS NULL AND updated_at < ?", t - STALE_DEVICE);
  await deps.db.run("DELETE FROM diagnostics WHERE received_at < ? AND kind <> 'performance'", t - KEEP_DIAGNOSTICS);
  await forgetShares(deps);
  await forgetOldOperations(deps);
  try { await forgetOldReports(deps, t); }
  catch { result.reportCleanupFailed = true; }
  await deps.db.run("DELETE FROM counts WHERE day < ?", new Date(t - KEEP_COUNTS).toISOString().slice(0, 10));
  if (deps.blobs?.expireTrash) {
    try {
      const cursor = await deps.db.first("SELECT account_id FROM job_cursors WHERE name='node-trash'");
      const after = await deps.blobs.expireTrash(t-30*86_400_000,cursor?.account_id ?? "",1000);
      await deps.db.run("INSERT INTO job_cursors(name,account_id) VALUES('node-trash',?) ON CONFLICT(name) DO UPDATE SET account_id=excluded.account_id",after);
    } catch { result.trashCleanupFailed=true; }
  }
  try { await sweepSenderImages(deps); } catch { result.senderCleanupFailed = true; }
  try { await sweepMailParts(deps); }
  catch { result.mailCleanupFailed = true; }
  if (deps.mailboxes) {
    try {
      const week = t - 7 * 24 * 60 * 60 * 1000;
      const boxes = await deps.db.all(ACTIVE_MAILBOXES_SQL, week);
      let armed = 0;
      let armFailed = false;
      await runPool(boxes, armConcurrency, async (b) => {
        try {
          await deps.mailboxes.get(b.google_sub).arm();
          armed++;
        } catch {
          armFailed = true;
        }
      });
      const waking = await deps.db.all(
        "SELECT google_sub, wake_at FROM mail_mailboxes WHERE wake_at IS NOT NULL AND (read_at IS NULL OR read_at <= ?) ORDER BY wake_at LIMIT 500", week);
      await runPool(waking, armConcurrency, async (b) => {
        try {
          await deps.mailboxes.get(b.google_sub).arm(Math.max(t, Number(b.wake_at)));
          armed++;
        } catch {
          armFailed = true;
        }
      });
      if (armed) result.mailboxes = armed;
      if (armFailed) result.mailboxesFailed = true;
    } catch { result.mailboxesFailed = true; }
    if (deps.config.mailPushTopic) {
      try {
        const due = await deps.db.all(DUE_MAIL_WATCHES_SQL, t + MAIL_WATCH_RENEW_BEFORE, MOST_RENEWALS_PER_RUN);
        let renewed = 0;
        let watchFailed = false;
        await runPool(due, googleConcurrency, async (b) => {
          try {
            if (await deps.mailboxes.get(b.google_sub).watch()) renewed++;
          } catch {
            watchFailed = true;
          }
        });
        if (due.length) result.mailWatches = { due: due.length, renewed };
        if (watchFailed) result.mailWatchesFailed = true;
      } catch { result.mailWatchesFailed = true; }
    }
  }
  return result;
}
