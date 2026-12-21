import { createVault } from "../crypto.js";
import { GoogleRefused } from "../google.js";
import {
  clampConcurrency,
  DB_BATCH_CHUNK,
  DEFAULT_GOOGLE_CONCURRENCY,
  MAX_GOOGLE_CONCURRENCY,
  runPool,
} from "../pool.js";
import { MINUTE } from "./slots.js";
import { STALE, rebuildSnapshot } from "./busy.js";
import { complete, deleteAtGoogle, liveRow, mail, patchTime, readHost, releaseInvite } from "./book.js";
import { GUEST_SESSION_MAX, forgetGuest } from "./guests.js";

const HOUR = 60 * MINUTE;
const DAY = 24 * HOUR;
const KEEP_BOOKINGS = 30 * DAY;
const KEEP_GUESTS = 730 * DAY;
const BATCH = 25;
export const GUEST_SESSIONS_SWEEP_SQL = "DELETE FROM sessions WHERE kind = 'guest' AND created_at < ?";
export const STALE_BOOKING_HOSTS_SQL = `SELECT s.account_id FROM busy_snapshot s JOIN booking_handles h ON h.account_id = s.account_id
  WHERE s.computed_at < ? ORDER BY s.computed_at, s.account_id LIMIT ?`;
export const STALE_GUEST_GRANTS_SQL = `SELECT sub, refresh_token FROM guest_grants
  WHERE status = 'ok' AND refresh_token IS NOT NULL AND COALESCE(checked_at, 0) < ? LIMIT ?`;

const googleConcurrency = (ctx) =>
  clampConcurrency(ctx.deps?.config?.jobGoogleConcurrency ?? ctx.config?.jobGoogleConcurrency, DEFAULT_GOOGLE_CONCURRENCY, MAX_GOOGLE_CONCURRENCY);

export async function bookingMinute(ctx) {
  const { db, now } = ctx.deps;
  const t = now();
  const concurrency = googleConcurrency(ctx);
  const out = { completed: 0, invited: 0, moved: 0, deleted: 0, reminded: 0 };
  await db.run("UPDATE bookings SET status = 'failed', next_at = NULL WHERE status = 'pending' AND end_at <= ?", t);
  const pending = await db.all("SELECT id FROM bookings WHERE status = 'pending' AND next_at <= ? AND end_at > ? ORDER BY next_at LIMIT ?", t, t, BATCH);
  await runPool(pending, concurrency, async (r) => {
    try {
      if ((await complete(ctx, r.id)) === "confirmed") out.completed++;
    } catch (error) {
      console.log(`booking: complete failed (${error?.name ?? "Error"})`);
    }
  });
  const invites = await db.all(
    "SELECT id FROM bookings WHERE status = 'confirmed' AND invite IN ('held', 'sending') AND next_at <= ? AND end_at > ? ORDER BY next_at LIMIT ?", t, t, BATCH);
  await runPool(invites, concurrency, async (r) => {
    try {
      if (await releaseInvite(ctx, r.id)) out.invited++;
    } catch (error) {
      console.log(`booking: invite failed (${error?.name ?? "Error"})`);
    }
  });
  const patches = await db.all(
    "SELECT id FROM bookings WHERE status = 'confirmed' AND patch_pending = 1 AND next_at <= ? AND end_at > ? ORDER BY next_at LIMIT ?", t, t, BATCH);
  await runPool(patches, concurrency, async (r) => {
    try {
      if (await patchTime(ctx, r.id, null, { fromJob: true })) out.moved++;
    } catch (error) {
      console.log(`booking: move failed (${error?.name ?? "Error"})`);
    }
  });
  const deletes = await db.all(
    "SELECT id FROM bookings WHERE status = 'cancelled' AND google_pending = 1 AND next_at <= ? AND end_at > ? ORDER BY next_at LIMIT ?", t, t, BATCH);
  await runPool(deletes, concurrency, async (r) => {
    try {
      if (await deleteAtGoogle(ctx, r.id)) out.deleted++;
    } catch (error) {
      console.log(`booking: delete failed (${error?.name ?? "Error"})`);
    }
  });
  await db.run("UPDATE bookings SET google_pending = 0, patch_pending = 0, next_at = NULL WHERE (google_pending = 1 OR patch_pending = 1) AND end_at <= ?", t);
  out.reminded = await reminders(ctx);
  return out;
}

export async function reminders(ctx) {
  const { db, now } = ctx.deps;
  const t = now();
  const concurrency = googleConcurrency(ctx);
  await db.batch([
    { sql: "UPDATE bookings SET reminded_24 = 2 WHERE reminded_24 = 0 AND status = 'confirmed' AND (timed_at > start_at - ? OR start_at <= ?)", params: [DAY, t + HOUR] },
    { sql: "UPDATE bookings SET reminded_1 = 2 WHERE reminded_1 = 0 AND status = 'confirmed' AND (timed_at > start_at - ? OR start_at <= ?)", params: [HOUR, t] },
  ]);
  const due = await db.all(
    `SELECT * FROM bookings WHERE status = 'confirmed' AND invite IN ('sent', 'failed') AND guest_email IS NOT NULL
       AND ((reminded_24 = 0 AND start_at <= ?) OR (reminded_1 = 0 AND start_at <= ?)) ORDER BY start_at LIMIT ?`, t + DAY, t + HOUR, BATCH);
  let sent = 0;
  await runPool(due, concurrency, async (row) => {
    try {
      const which = row.reminded_1 === 0 && Number(row.start_at) <= t + HOUR ? "reminded_1" : "reminded_24";
      const claimed = await db.run(`UPDATE bookings SET ${which} = 1 WHERE id = ? AND ${which} = 0`, row.id);
      if (!claimed.changes) return;
      const host = await readHost(ctx, { account: row.account_id });
      const live = await liveRow(ctx, row);
      if (live.changed === "cancelled") { await mail(ctx, "cancelled", live, host); return; }
      if (live.changed === "moved") { await mail(ctx, "moved", live, host); return; }
      if (live.status === "cancelled") return;
      if (await mail(ctx, which === "reminded_1" ? "reminder1" : "reminder24", live, host)) sent++;
    } catch (error) {
      console.log(`booking: reminder failed (${error?.name ?? "Error"})`);
    }
  });
  return sent;
}

export async function reconcile(ctx, account, horizon, concurrency = googleConcurrency(ctx)) {
  const { db } = ctx.deps;
  if (!horizon?.busy) return 0;
  const seen = new Map(horizon.busy.filter((b) => b[2]).map((b) => [b[2], b]));
  const read = (row) => (horizon.calendars ?? []).some((c) => c.sub === row.calendar_sub && (c.id === row.calendar_id || (row.calendar_id === "primary" && c.primary)));
  const rows = await db.all(
    "SELECT * FROM bookings WHERE account_id = ? AND status = 'confirmed' AND invite IN ('sent', 'failed') AND patch_pending = 0 AND start_at >= ? AND end_at <= ?",
    account, horizon.from, horizon.to);
  const drifted = rows.filter((row) => {
    if (!read(row)) return false;
    const b = seen.get(row.id);
    return !(b && b[0] === Number(row.start_at) && b[1] === Number(row.end_at));
  });
  let hostPromise = null;
  const loadHost = () => (hostPromise ??= readHost(ctx, { account }));
  let told = 0;
  await runPool(drifted, concurrency, async (row) => {
    try {
      const live = await liveRow(ctx, row);
      if (!live.changed) return;
      const host = await loadHost();
      if (await mail(ctx, live.changed, live, host)) told++;
    } catch (error) {
      console.log(`booking: reconcile failed (${error?.name ?? "Error"})`);
    }
  });
  return told;
}

export async function bookingQuarter(ctx) {
  const { deps } = ctx;
  const { db, now } = deps;
  const t = now();
  const concurrency = googleConcurrency(ctx);
  const out = { rebuilt: 0, told: 0, swept: 0, guests: 0, checked: 0 };
  const stale = await db.all(STALE_BOOKING_HOSTS_SQL, t - STALE, BATCH);
  await runPool(stale, concurrency, async ({ account_id }) => {
    try {
      const written = await rebuildSnapshot(deps, account_id, { vault: ctx.vault, serial: true });
      if (written) {
        out.rebuilt++;
        const told = await reconcile(ctx, account_id, written.horizon, 1);
        out.told += told;
      }
    } catch (error) { console.log(`booking: snapshot failed (${error?.name ?? "Error"})`); }
  });
  const swept = await db.run("DELETE FROM bookings WHERE end_at < ?", t - KEEP_BOOKINGS);
  out.swept = swept.changes;
  await db.batch([
    { sql: GUEST_SESSIONS_SWEEP_SQL, params: [t - GUEST_SESSION_MAX] },
    { sql: "DELETE FROM email_codes WHERE expires_at < ? AND window_at < ?", params: [t, t - DAY] },
  ]);
  const staleGuests = await db.all("SELECT account_id FROM guests WHERE last_seen_at < ? LIMIT ?", t - KEEP_GUESTS, BATCH);
  await runPool(staleGuests, concurrency, async (g) => {
    try {
      await forgetGuest(deps, ctx.vault, g.account_id);
      out.guests++;
    } catch (error) {
      console.log(`booking: forget guest failed (${error?.name ?? "Error"})`);
    }
  });
  const staleGrants = await db.all(STALE_GUEST_GRANTS_SQL, t - DAY, 100);
  const updates = [];
  await runPool(staleGrants, concurrency, async (g) => {
    try {
      await deps.google.refresh(await ctx.vault.open(`guest:${g.sub}`, g.refresh_token));
      updates.push({
        sql: "UPDATE guest_grants SET checked_at = ? WHERE sub = ? AND refresh_token = ? AND status = 'ok'",
        params: [t, g.sub, g.refresh_token], checked: true,
      });
    } catch (error) {
      if (error instanceof GoogleRefused) updates.push({
        sql: "UPDATE guest_grants SET status = 'refused', refresh_token = NULL, updated_at = ? WHERE sub = ? AND refresh_token = ? AND status = 'ok'",
        params: [t, g.sub, g.refresh_token], checked: false,
      });
    }
  });
  for (let offset = 0; offset < updates.length; offset += DB_BATCH_CHUNK) {
    const chunk = updates.slice(offset, offset + DB_BATCH_CHUNK);
    const results = await db.batch(chunk);
    for (let i = 0; i < chunk.length; i++) {
      if (chunk[i].checked) out.checked += results[i].changes;
    }
  }
  return out;
}

export function bookingContext(deps, { push, signer }) {
  return { deps, vault: createVault(deps.config.tokenKey, deps.random), signer, config: deps.config, push };
}
