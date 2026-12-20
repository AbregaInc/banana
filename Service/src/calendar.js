import { GoogleRefused } from "./google.js";
import { newId, newSecret, uuid } from "./crypto.js";
import {
  batchInChunks,
  clampConcurrency,
  DB_BATCH_CHUNK,
  DEFAULT_GOOGLE_CONCURRENCY,
  MAX_GOOGLE_CONCURRENCY,
  runPool,
} from "./pool.js";

export const WATCH_TTL_SECONDS = 7 * 24 * 60 * 60;
const RETRY_FIRST = 15 * 60 * 1000;
const RETRY_MOST = 24 * 60 * 60 * 1000;

export const backoff = (failures) => Math.min(RETRY_FIRST * 2 ** Math.max(0, failures - 1), RETRY_MOST);

export function audit(deps, account, action) {
  return {
    sql: "INSERT INTO audit (id, account_id, at, action) VALUES (?, ?, ?, ?)",
    params: [newId(deps.random), account, deps.now(), action],
  };
}

export function forgetUnwatched(sub) {
  return ["alerts", "event_state", "calendar_sync"].map((table) => ({
    sql: `DELETE FROM ${table} WHERE ${sub === undefined ? "" : "google_sub = ? AND "}NOT EXISTS
            (SELECT 1 FROM watches w WHERE w.google_sub = ${table}.google_sub AND w.calendar_id = ${table}.calendar_id)`,
    params: sub === undefined ? [] : [sub],
  }));
}

export async function markRefused(deps, link) {
  const changed = await deps.db.run(
    "UPDATE google_links SET status = 'refused', refresh_token = NULL, updated_at = ? WHERE sub = ? AND status = 'ok'",
    deps.now(), link.sub);
  link.status = "refused";
  link.refresh_token = null;
  if (!changed.changes) return;
  const working = await deps.db.first("SELECT COUNT(*) AS n FROM google_links WHERE account_id = ? AND status = 'ok'", link.account_id);
  const statements = [
    { sql: "DELETE FROM watches WHERE google_sub = ?", params: [link.sub] },
    ...forgetUnwatched(link.sub),
    audit(deps, link.account_id, "google_refused"),
  ];
  if (!Number(working?.n)) {
    statements.push({ sql: "DELETE FROM sessions WHERE account_id = ?", params: [link.account_id] },
                    audit(deps, link.account_id, "signed_out"));
  } else {
    statements.push({ sql: "UPDATE sessions SET ended_at = ? WHERE account_id = ? AND kind = 'person' AND google_sub = ? AND ended_at IS NULL", params: [deps.now(), link.account_id, link.sub] });
  }
  await deps.db.batch(statements);
}

export async function accessToken(deps, vault, link) {
  if (link.status !== "ok" || !link.refresh_token) throw new GoogleRefused("link refused");
  const refresh = await vault.open(link.sub, link.refresh_token);
  try {
    return (await deps.google.refresh(refresh)).accessToken;
  } catch (error) {
    if (error instanceof GoogleRefused) await markRefused(deps, link);
    throw error;
  }
}

export async function addWatch(deps, link, calendarId, access, replacing = null) {
  const id = uuid(deps.random);
  const secret = newSecret(deps.random);
  const created = deps.now();
  const answer = await deps.google.watch(access, calendarId, {
    id, token: secret, address: `${deps.config.publicUrl}/v1/google/notify`, ttlSeconds: WATCH_TTL_SECONDS,
  });
  const expires = Number.isFinite(answer.expiration) && answer.expiration > 0 ? answer.expiration : created + WATCH_TTL_SECONDS * 1000;
  const insert = {
    sql: `INSERT OR IGNORE INTO watches (channel_id, account_id, google_sub, calendar_id, resource_id, secret, expires_at, status, failures, retry_at, created_at, first_read_pending)
          VALUES (?, ?, ?, ?, ?, ?, ?, 'live', 0, NULL, ?,
            CASE WHEN EXISTS (SELECT 1 FROM calendar_sync c WHERE c.google_sub = ? AND c.calendar_id = ?) THEN 0 ELSE 1 END)`,
    params: [id, link.account_id, link.sub, calendarId, answer.resourceId, secret, expires, created, link.sub, calendarId],
  };
  const results = await deps.db.batch(replacing ? [{ sql: "DELETE FROM watches WHERE channel_id = ?", params: [replacing] }, insert] : [insert]);
  const row = results[results.length - 1];
  if (!row.changes) {
    await stopWatch(deps, access, { channel_id: id, resource_id: answer.resourceId, status: "live" });
    return null;
  }
  return id;
}

export async function stopWatch(deps, access, row) {
  if (!access || !row.resource_id || row.status !== "live") return;
  try { await deps.google.stop(access, { id: row.channel_id, resourceId: row.resource_id }); } catch { }
}

const AUDIT_FAILURES_EVERY = 60 * 60 * 1000;
export const MOST_WATCH_FAILURES = 14;

function auditFailure(deps, account) {
  return {
    sql: `INSERT INTO audit (id, account_id, at, action) SELECT ?, ?, ?, 'watch_failed'
          WHERE NOT EXISTS (SELECT 1 FROM audit WHERE account_id = ? AND action = 'watch_failed' AND at > ?)`,
    params: [newId(deps.random), account, deps.now(), account, deps.now() - AUDIT_FAILURES_EVERY],
  };
}

async function addFailed(deps, link, calendarId, failures = 1) {
  const t = deps.now();
  await deps.db.batch([
    { sql: `INSERT OR IGNORE INTO watches (channel_id, account_id, google_sub, calendar_id, resource_id, secret, expires_at, status, failures, retry_at, created_at)
            VALUES (?, ?, ?, ?, NULL, ?, NULL, 'failed', ?, ?, ?)`,
      params: [uuid(deps.random), link.account_id, link.sub, calendarId, newSecret(deps.random), failures, t + backoff(failures), t] },
    auditFailure(deps, link.account_id),
  ]);
}

export async function postpone(deps, row) {
  const failures = Number(row.failures ?? 0) + 1;
  const change = failures >= MOST_WATCH_FAILURES
    ? { sql: "DELETE FROM watches WHERE channel_id = ?", params: [row.channel_id] }
    : { sql: "UPDATE watches SET failures = ?, retry_at = ? WHERE channel_id = ?", params: [failures, deps.now() + backoff(failures), row.channel_id] };
  await deps.db.batch([change, auditFailure(deps, row.account_id)]);
}

export async function reconcile(deps, vault, link, ids) {
  if (!link.refresh_token) return;
  const rows = await deps.db.all("SELECT * FROM watches WHERE google_sub = ? AND managed_by = 'service'", link.sub);
  const wanted = new Set(ids);
  const failedWait = new Set(rows.filter((r) => r.status === "failed").map((r) => r.calendar_id));
  const have = new Set(rows.map((r) => r.calendar_id));
  const gone = rows.filter((r) => !wanted.has(r.calendar_id));
  const added = ids.filter((id) => !have.has(id) && !failedWait.has(id));
  if (!gone.length && !added.length) return;

  let access = null;
  try { access = await accessToken(deps, vault, link); }
  catch (error) {
    if (error instanceof GoogleRefused) return;
    console.log(`calendars: no access token (${error.name})`);
  }

  const concurrency = clampConcurrency(deps.config?.jobGoogleConcurrency, DEFAULT_GOOGLE_CONCURRENCY, MAX_GOOGLE_CONCURRENCY);

  if (gone.length) {
    await runPool(gone, concurrency, (row) => stopWatch(deps, access, row));
    await batchInChunks(
      deps.db,
      gone.map((row) => ({ sql: "DELETE FROM watches WHERE channel_id = ?", params: [row.channel_id] })),
      DB_BATCH_CHUNK,
    );
    await deps.db.batch(forgetUnwatched(link.sub));
  }
  await runPool(added, concurrency, async (id) => {
    if (!access) { await addFailed(deps, link, id); return; }
    try { await addWatch(deps, link, id, access); }
    catch (error) {
      console.log(`calendars: watch failed (${error.status ?? error.name})`);
      await addFailed(deps, link, id);
    }
  });
}

export async function forget(deps, vault, link) {
  let refresh = null;
  try { refresh = link.refresh_token ? await vault.open(link.sub, link.refresh_token) : null; } catch { refresh = null; }
  if (!refresh) return;
  const live = await deps.db.all("SELECT channel_id, resource_id, status FROM watches WHERE google_sub = ? AND status = 'live'", link.sub);
  if (live.length && link.status === "ok") {
    try {
      const access = (await deps.google.refresh(refresh)).accessToken;
      const concurrency = clampConcurrency(deps.config?.jobGoogleConcurrency, DEFAULT_GOOGLE_CONCURRENCY, MAX_GOOGLE_CONCURRENCY);
      await runPool(live, concurrency, (row) => stopWatch(deps, access, row));
    } catch { }
  }
  try { await deps.google.revoke(refresh); } catch { }
}
