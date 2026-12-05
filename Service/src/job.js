// The 15-minute job: renews calendar watches a day before Google ends them, retries the ones that
// failed, and once a day makes sure Google still says yes to each working link (a refused one ends
// its watches, and with the account's last working link its sessions). Links Google refused are
// skipped until the person connects them again.

import { GoogleRefused } from "./google.js";
import { createVault } from "./crypto.js";
import { accessToken, addWatch, forgetUnwatched, postpone, stopWatch } from "./calendar.js";
import {sweepMailParts} from "./mail-uploads.js";
import { KEEP as KEEP_DIAGNOSTICS } from "./diagnostics.js";
import { forgetOldReports } from "./reports.js";
import { forgetShares } from "./anonymous-shares.js";
import { forgetOldOperations } from "./provider-operation.js";
import { sweepSenderImages } from "./sender-images.js";
import { SESSION_PROOF } from "./sessions.js";

const RENEW_BEFORE = 24 * 60 * 60 * 1000;
const MAIL_WATCH_RENEW_BEFORE = 24 * 60 * 60 * 1000;
const CHECK_EVERY = 24 * 60 * 60 * 1000;
const CHECKS_PER_RUN = 200;
const STALE_DEVICE = 30 * 24 * 60 * 60 * 1000;
const KEEP_COUNTS = 400 * 24 * 60 * 60 * 1000;
const KEEP_ENDED_SESSIONS = 30 * 24 * 60 * 60 * 1000;
const MOST_RENEWALS_PER_RUN = 200;   // Google calls a minute from the job; the rest wait a minute

/** @param {import("./app.js").Deps} deps */
export async function runJob(deps) {
  const vault = createVault(deps.config.tokenKey, deps.random);
  const t = deps.now();
  const due = await deps.db.all(
    `SELECT w.*, g.refresh_token AS link_refresh_token, g.status AS link_status, g.account_id AS link_account_id
     FROM watches w JOIN google_links g ON g.sub = w.google_sub
     WHERE g.status = 'ok' AND w.managed_by = 'service' AND (w.retry_at IS NULL OR w.retry_at <= ?)
       AND ((w.status = 'live' AND w.expires_at < ?) OR w.status = 'failed')
     ORDER BY COALESCE(w.retry_at, w.expires_at), w.channel_id LIMIT ?`, t, t + RENEW_BEFORE, MOST_RENEWALS_PER_RUN);   // the oldest need first

  const result = { renewed: 0, retried: 0, failed: 0, refused: 0 };
  const bySub = new Map();
  for (const row of due) (bySub.get(row.google_sub) ?? bySub.set(row.google_sub, []).get(row.google_sub)).push(row);

  for (const [sub, rows] of bySub) {
    const link = { sub, account_id: rows[0].link_account_id, refresh_token: rows[0].link_refresh_token, status: rows[0].link_status };
    let access;
    try { access = await accessToken(deps, vault, link); }
    catch (error) {
      if (error instanceof GoogleRefused) { result.refused++; continue; }
      for (const row of rows) { await postpone(deps, row); result.failed++; }
      continue;
    }
    for (const row of rows) {
      try {
        // The new channel first, so no change goes unnoticed; then the old one ends.
        await addWatch(deps, link, row.calendar_id, access, row.channel_id);
        await stopWatch(deps, access, row);
        if (row.status === "live") result.renewed++; else result.retried++;
      } catch (error) {
        console.log(`job: watch failed (${error.status ?? error.name})`);
        await postpone(deps, row);
        result.failed++;
      }
    }
  }
  // Sessions that ended (their Google account was disconnected or refused) or that lost their
  // proof go a month on: until then their apps are told to prove themselves again.
  await deps.db.run(
    `DELETE FROM sessions WHERE kind = 'person' AND (ended_at < ? OR (COALESCE(proven_at, created_at) < ?
       AND NOT EXISTS (SELECT 1 FROM google_links g WHERE g.sub = sessions.google_sub AND g.account_id = sessions.account_id AND g.refresh_token IS NOT NULL)))`,
    t - KEEP_ENDED_SESSIONS, t - SESSION_PROOF - KEEP_ENDED_SESSIONS);
  await deps.db.run("DELETE FROM sessions WHERE (kind='web' AND created_at<?) OR (kind='web-handoff' AND created_at<=?)", t-SESSION_PROOF,t-60_000);
  await deps.db.run("DELETE FROM sessions WHERE token_hash IN (SELECT token_hash FROM retired_legacy_sessions WHERE at<? LIMIT 500)",t-KEEP_ENDED_SESSIONS);
  await deps.db.run("DELETE FROM deleted_sessions WHERE deleted_at < ?", t - KEEP_ENDED_SESSIONS);
  // Once a day per working link: does Google still say yes?
  result.checked = 0;
  const stale = await deps.db.all(
    `SELECT sub, account_id, refresh_token, status FROM google_links
     WHERE status = 'ok' AND refresh_token IS NOT NULL AND (checked_at IS NULL OR checked_at < ?) ORDER BY checked_at, sub LIMIT ?`,
    t - CHECK_EVERY, CHECKS_PER_RUN);
  for (const link of stale) {
    try {
      await accessToken(deps, vault, link);
      await deps.db.run("UPDATE google_links SET checked_at = ? WHERE sub = ?", t, link.sub);
      result.checked++;
    } catch (error) {
      if (error instanceof GoogleRefused) result.refused++;   // markRefused has done the rest
    }
  }
  // Device-made channels that ended (the devices renew theirs) or never got confirmed are forgotten.
  await deps.db.run(
    "DELETE FROM watches WHERE managed_by = 'device' AND ((status = 'live' AND expires_at < ?) OR (status = 'pending' AND created_at < ?))",
    t, t - RENEW_BEFORE);
  // And what was read for alerts on calendars nothing watches any more.
  await deps.db.batch(forgetUnwatched());
  // A device that lost its push token (Apple said it's gone: a reinstall, a build replaced) and
  // hasn't checked in for a month is gone too; one that comes back registers itself again.
  await deps.db.run("DELETE FROM devices WHERE push_token IS NULL AND updated_at < ?", t - STALE_DEVICE);
  // Crash and performance reports go after 90 days; usage totals after 400 days.
  await deps.db.run("DELETE FROM diagnostics WHERE received_at < ?", t - KEEP_DIAGNOSTICS);
  await forgetShares(deps);
  await forgetOldOperations(deps);
  // Problem reports too, with their objects; a failed delete leaves the row for the next sweep.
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
  // Optional Mail storage cleanup must not interrupt Calendar watch renewal or link checks.
  // Failed object deletion leaves its row for the next sweep.
  try { await sweepMailParts(deps); }
  catch { result.mailCleanupFailed = true; }
  // Shared mailboxes a device read this week: their alarm is set (an alarm that was lost is set again).
  // And any other with a snooze to wake: its alarm is set for that time, so it returns with every
  // device asleep.
  if (deps.mailboxes) {
    try {
      const week = t - 7 * 24 * 60 * 60 * 1000;
      const boxes = await deps.db.all("SELECT google_sub FROM mail_mailboxes WHERE read_at > ? ORDER BY read_at DESC LIMIT 500", week);
      for (const b of boxes) await deps.mailboxes.get(b.google_sub).arm();
      const waking = await deps.db.all(
        "SELECT google_sub, wake_at FROM mail_mailboxes WHERE wake_at IS NOT NULL AND (read_at IS NULL OR read_at <= ?) ORDER BY wake_at LIMIT 500", week);
      for (const b of waking) await deps.mailboxes.get(b.google_sub).arm(Math.max(t, Number(b.wake_at)));
      if (boxes.length + waking.length) result.mailboxes = boxes.length + waking.length;
    } catch { result.mailboxesFailed = true; }
    // Gmail watches (MAIL-CLOUD-SYNC §2a) end after 7 days: each is renewed a day before, and one
    // that never started (or failed) is started. A mailbox whose access is gone wipes itself.
    if (deps.config.mailPushTopic) {
      try {
        const due = await deps.db.all(`SELECT google_sub FROM mail_mailboxes WHERE watch_expires_at IS NULL OR watch_expires_at < ?
          ORDER BY COALESCE(watch_expires_at, 0), google_sub LIMIT ?`, t + MAIL_WATCH_RENEW_BEFORE, MOST_RENEWALS_PER_RUN);
        let renewed = 0;
        for (const b of due) if (await deps.mailboxes.get(b.google_sub).watch()) renewed++;
        if (due.length) result.mailWatches = { due: due.length, renewed };
      } catch { result.mailWatchesFailed = true; }
    }
  }
  return result;
}
