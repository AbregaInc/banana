import { jobAccounts, advanceJobCursor } from "./job-accounts.js";

import { personalSpace } from "./sync-routes.js";
import { calendarNotifies } from "./calendar-preferences.js";
import { accessToken } from "./calendar.js";
import { createVault, sha256Hex } from "./crypto.js";
import { GoogleError, GoogleRefused } from "./google.js";
import { DEFAULT_LEADS, alertId, alertPayload, clearPayload, collapseId, decide } from "./alerts.js";
import {
  clampConcurrency,
  DEFAULT_GOOGLE_CONCURRENCY,
  MAX_GOOGLE_CONCURRENCY,
  runPool,
} from "./pool.js";

const DAY = 24 * 60 * 60 * 1000;
export const READ_BACK = DAY;
export const READ_AHEAD = 30 * DAY;
export const KEEP_DONE = DAY;
export const DISPATCH_WINDOW = 60 * 1000;
export const ALERTS_PER_RUN = 200, ALERTS_PER_ACCOUNT = 20;


export async function alertSettings(db, account) {
  const row = await db.first("SELECT alert_leads, time_zone FROM accounts WHERE id = ?", account);
  let leads = DEFAULT_LEADS;
  try { const parsed = JSON.parse(row?.alert_leads ?? "null"); if (Array.isArray(parsed)) leads = parsed; } catch { }
  return { leads, timeZone: row?.time_zone ?? null };
}

export const MOST_EVENTS_PER_READ = 2500;
const READ_CHUNK = 500;
const WRITE_CHUNK = 250;
const BATCH_STATEMENTS = 100;

export const EVENT_STATE_BATCH = `SELECT event_id, start_at, end_at, status, response, title_hash
  FROM event_state
  WHERE google_sub = ? AND calendar_id = ? AND event_id IN (SELECT value FROM json_each(?))`;

export const PENDING_ALERTS_BATCH = `SELECT event_id, id
  FROM alerts
  WHERE google_sub = ? AND calendar_id = ? AND event_id IN (SELECT value FROM json_each(?)) AND status = 'pending'`;

export const KNOWN_SERIES_BATCH = `SELECT s.value AS series
  FROM json_each(?) s
  WHERE EXISTS (
    SELECT 1 FROM event_state
    WHERE google_sub = ? AND calendar_id = ? AND event_id = s.value
  ) OR EXISTS (
    SELECT 1 FROM event_state
    WHERE google_sub = ? AND calendar_id = ? AND event_id >= s.value || '_' AND event_id < s.value || '\`'
  )`;

export const DELETE_PENDING_ALERTS_BATCH = `DELETE FROM alerts
  WHERE id IN (SELECT value FROM json_each(?)) AND +status = 'pending'`;

export const DELETE_EVENT_STATE_BATCH = `DELETE FROM event_state
  WHERE google_sub = ? AND calendar_id = ? AND event_id IN (SELECT value FROM json_each(?))`;

const UPSERT_ALERTS_BATCH = `INSERT INTO alerts (id, account_id, google_sub, calendar_id, event_id, kind, due_at, title, body, status, created_at)
  SELECT json_extract(value, '$[0]'), ?, ?, ?, json_extract(value, '$[1]'), json_extract(value, '$[2]'),
         json_extract(value, '$[3]'), json_extract(value, '$[4]'), json_extract(value, '$[5]'), 'pending', ?
  FROM json_each(?) WHERE true
  ON CONFLICT (id) DO UPDATE SET due_at = excluded.due_at, title = excluded.title, body = excluded.body
    WHERE alerts.status = 'pending'`;

const UPSERT_EVENT_STATE_BATCH = `INSERT INTO event_state (google_sub, calendar_id, event_id, start_at, end_at, status, response, title_hash, updated_at)
  SELECT ?, ?, json_extract(value, '$[0]'), json_extract(value, '$[1]'), json_extract(value, '$[2]'),
         json_extract(value, '$[3]'), json_extract(value, '$[4]'), json_extract(value, '$[5]'), ?
  FROM json_each(?) WHERE true
  ON CONFLICT (google_sub, calendar_id, event_id) DO UPDATE SET start_at = excluded.start_at, end_at = excluded.end_at,
    status = excluded.status, response = excluded.response, title_hash = excluded.title_hash, updated_at = excluded.updated_at`;

const INSERT_EVENT_STATE_IGNORE_BATCH = `INSERT INTO event_state (google_sub, calendar_id, event_id, start_at, end_at, status, response, title_hash, updated_at)
  SELECT ?, ?, json_extract(value, '$[0]'), json_extract(value, '$[1]'), json_extract(value, '$[2]'),
         json_extract(value, '$[3]'), json_extract(value, '$[4]'), json_extract(value, '$[5]'), ?
  FROM json_each(?) WHERE true
  ON CONFLICT (google_sub, calendar_id, event_id) DO NOTHING`;

export const CLAIM_SERIES_BATCH = `INSERT OR IGNORE INTO series_invitations (account_id, series_hash, first_seen_at)
  SELECT ?, value, ? FROM json_each(?) RETURNING series_hash`;

function* chunks(items, size) {
  for (let i = 0; i < items.length; i += size) yield items.slice(i, i + size);
}

async function loadEventStates(db, sub, calendarId, eventIds) {
  const map = new Map();
  for (const part of chunks(eventIds, READ_CHUNK)) {
    const rows = await db.all(EVENT_STATE_BATCH, sub, calendarId, JSON.stringify(part));
    for (const row of rows) {
      map.set(row.event_id, {
        start_at: row.start_at,
        end_at: row.end_at,
        status: row.status,
        response: row.response,
        title_hash: row.title_hash,
      });
    }
  }
  return map;
}

async function loadPendingAlerts(db, sub, calendarId, eventIds) {
  const map = new Map();
  for (const part of chunks(eventIds, READ_CHUNK)) {
    const rows = await db.all(PENDING_ALERTS_BATCH, sub, calendarId, JSON.stringify(part));
    for (const row of rows) {
      let set = map.get(row.event_id);
      if (!set) { set = new Set(); map.set(row.event_id, set); }
      set.add(row.id);
    }
  }
  return map;
}

async function claimSeriesInvitations(db, accountId, hashes, now) {
  const set = new Set();
  for (const part of chunks(hashes, WRITE_CHUNK)) {
    const rows = await db.all(CLAIM_SERIES_BATCH, accountId, now, JSON.stringify(part));
    for (const row of rows) set.add(row.series_hash);
  }
  return set;
}

async function loadKnownSeries(db, sub, calendarId, seriesIds) {
  const set = new Set();
  for (const part of chunks(seriesIds, READ_CHUNK)) {
    const rows = await db.all(KNOWN_SERIES_BATCH, JSON.stringify(part), sub, calendarId, sub, calendarId);
    for (const row of rows) set.add(row.series);
  }
  return set;
}

async function flushBatch(db, statements) {
  for (const part of chunks(statements, BATCH_STATEMENTS)) await db.batch(part);
}

const sortAndCapEvents = (events) => [...(events ?? [])].sort((a, b) =>
  Date.parse(a.start?.dateTime ?? a.start?.date ?? "") - Date.parse(b.start?.dateTime ?? b.start?.date ?? "")).slice(0, MOST_EVENTS_PER_READ);

export async function syncCalendar(deps, vault, link, calendarId) {
  const { db, now } = deps;
  const t = now();
  const result = { read: 0, alerts: 0, sent: 0, full: false, truncated: 0 };
  if (!link.refresh_token || link.status !== "ok") return { ...result, skipped: "no access" };
  let access;
  try { access = await accessToken(deps, vault, link); }
  catch (error) { return { ...result, skipped: error instanceof GoogleRefused ? "refused" : "no token" }; }

  const sync = await db.first("SELECT sync_token FROM calendar_sync WHERE google_sub = ? AND calendar_id = ?", link.sub, calendarId);
  let page;
  let baseline = false;
  if (sync?.sync_token) {
    try { page = await deps.google.listEvents(access, calendarId, { syncToken: sync.sync_token }); }
    catch (error) {
      if (!(error instanceof GoogleError && error.status === 410)) throw error;
      page = null;
    }
  }
  if (!page) {
    baseline = !sync;
    page = await deps.google.listEvents(access, calendarId, { timeMin: new Date(t - READ_BACK).toISOString(), timeMax: new Date(t + READ_AHEAD).toISOString() });
    result.full = true;
  }
  const { leads, timeZone } = await alertSettings(db, link.account_id);
  const immediate = [];
  const seenSeries = new Set();
  const events = sortAndCapEvents(page.events);
  result.truncated = Math.max(0, (page.events?.length ?? 0) - events.length);
  const validEvents = events.filter((event) => event?.id);
  result.read = validEvents.length;

  const uniqueEventIds = [...new Set(validEvents.map((event) => event.id))];
  const previousById = await loadEventStates(db, link.sub, calendarId, uniqueEventIds);

  const candidates = [];
  const seriesKeyMap = new Map();
  const seriesIdsToCheck = new Set();
  const candidateEventIds = new Set();
  for (const event of validEvents) {
    const previous = previousById.get(event.id) ?? null;
    const d = decide({ event, calendarId, selfEmail: link.email, now: t, leads, timeZone, previous, baseline });
    const alerts = withinMonth(d.alerts, t);
    const unchanged = previous && d.state && ["start_at", "end_at", "status", "response", "title_hash"].every((k) => (previous[k] ?? null) === (d.state[k] ?? null));
    if (unchanged && !alerts.length) continue;
    if (d.state) previousById.set(event.id, d.state);
    else previousById.delete(event.id);
    const series = event.recurringEventId || (event.recurrence?.length ? event.id : null);
    const announcement = (a) => a.kind === "invite" || (a.kind === "changed" && !previous);
    const needsSeriesCheck = Boolean(series && (baseline || alerts.some(announcement)));
    let seriesKey = null;
    if (needsSeriesCheck) {
      seriesKey = event.iCalUID || JSON.stringify([calendarId, series]);
      if (!seriesKeyMap.has(seriesKey)) seriesKeyMap.set(seriesKey, null);
      if (!baseline) seriesIdsToCheck.add(series);
    }
    candidateEventIds.add(event.id);
    candidates.push({ event, previous, d, alerts, series, needsSeriesCheck, seriesKey });
  }

  for (const key of seriesKeyMap.keys()) seriesKeyMap.set(key, await sha256Hex(key));
  const knownSeries = !baseline && seriesIdsToCheck.size
    ? await loadKnownSeries(db, link.sub, calendarId, [...seriesIdsToCheck])
    : new Set();
  const pendingByEventId = candidateEventIds.size
    ? await loadPendingAlerts(db, link.sub, calendarId, [...candidateEventIds])
    : new Map();

  const alertsToDelete = new Set();
  const alertsToUpsert = new Map();
  const eventStatesToUpsert = new Map();
  const eventStatesToDelete = new Set();
  const claimedInvitations = await claimSeriesInvitations(db, link.account_id, [...new Set(seriesKeyMap.values())], t);
  const writtenEventIds = new Set();
  const writtenSeriesPrefixes = new Set();

  for (const item of candidates) {
    const { event, previous, d, series, needsSeriesCheck, seriesKey } = item;
    let alerts = item.alerts;
    const announcement = (a) => a.kind === "invite" || (a.kind === "changed" && !previous);
    if (needsSeriesCheck) {
      const seriesHash = seriesKeyMap.get(seriesKey);
      if (seenSeries.has(seriesHash)) alerts = alerts.filter((a) => !announcement(a));
      else {
        seenSeries.add(seriesHash);
        const known = knownSeries.has(series) || writtenEventIds.has(series) || writtenSeriesPrefixes.has(series);
        if (baseline || known || !claimedInvitations.has(seriesHash)) alerts = alerts.filter((a) => !announcement(a));
      }
    }
    alerts = alerts.map((a) => (a.kind === "invite" && series ? { ...a, id: alertId(calendarId, series, "invite") } : a));
    const keep = new Set(alerts.map((a) => a.id));
    const pending = pendingByEventId.get(event.id) ?? new Set();
    const nextPending = new Set();
    for (const id of pending) {
      if (keep.has(id)) nextPending.add(id);
      else {
        alertsToDelete.add(id);
        alertsToUpsert.delete(id);
      }
    }
    for (const a of alerts) {
      const targetEventId = a.kind === "invite" && series ? series : event.id;
      alertsToDelete.delete(a.id);
      alertsToUpsert.set(a.id, [a.id, targetEventId, a.kind, a.dueAt, a.title, a.body]);
      if (targetEventId === event.id) nextPending.add(a.id);
    }
    pendingByEventId.set(event.id, nextPending);
    if (d.state) {
      eventStatesToDelete.delete(event.id);
      eventStatesToUpsert.set(event.id, [event.id, d.state.start_at ?? null, d.state.end_at ?? null, d.state.status, d.state.response ?? null, d.state.title_hash]);
      writtenEventIds.add(event.id);
      if (event.recurringEventId && event.id.startsWith(`${event.recurringEventId}_`)) writtenSeriesPrefixes.add(event.recurringEventId);
    } else {
      eventStatesToUpsert.delete(event.id);
      eventStatesToDelete.add(event.id);
    }
    result.alerts += alerts.length;
    for (const a of alerts) if (a.dueAt <= t) immediate.push(a.id);
  }

  const statements = [];
  for (const part of chunks([...alertsToDelete], WRITE_CHUNK)) {
    statements.push({ sql: DELETE_PENDING_ALERTS_BATCH, params: [JSON.stringify(part)] });
  }
  for (const part of chunks([...alertsToUpsert.values()], WRITE_CHUNK)) {
    statements.push({ sql: UPSERT_ALERTS_BATCH, params: [link.account_id, link.sub, calendarId, t, JSON.stringify(part)] });
  }
  for (const part of chunks([...eventStatesToUpsert.values()], WRITE_CHUNK)) {
    statements.push({ sql: UPSERT_EVENT_STATE_BATCH, params: [link.sub, calendarId, t, JSON.stringify(part)] });
  }
  for (const part of chunks([...eventStatesToDelete], WRITE_CHUNK)) {
    statements.push({ sql: DELETE_EVENT_STATE_BATCH, params: [link.sub, calendarId, JSON.stringify(part)] });
  }
  statements.push({
    sql: `INSERT INTO calendar_sync (google_sub, calendar_id, sync_token, read_at, planned_at) VALUES (?, ?, ?, ?, ?)
          ON CONFLICT (google_sub, calendar_id) DO UPDATE SET sync_token = excluded.sync_token, read_at = excluded.read_at,
            planned_at = COALESCE(excluded.planned_at, calendar_sync.planned_at)`,
    params: [link.sub, calendarId, page.syncToken ?? null, t, result.full ? t : null],
  });
  statements.push({
    sql: "UPDATE watches SET first_read_pending = 0 WHERE google_sub = ? AND calendar_id = ? AND first_read_pending = 1",
    params: [link.sub, calendarId],
  });
  await flushBatch(db, statements);
  for (const id of immediate) result.sent += await sendAlert(deps, id);
  return result;
}

const withinMonth = (alerts, now) => alerts.filter((a) => a.kind !== "lead" || a.dueAt <= now + READ_AHEAD);

const PLAN_EVERY = DAY;
const PLANS_PER_RUN = 5;
const PLAN_RETRY = 60 * 60 * 1000;

export const PLAN_AHEAD_SQL = `SELECT g.sub, g.account_id, g.email, g.refresh_token, g.status, c.calendar_id, c.read_at
  FROM calendar_sync c JOIN google_links g ON g.sub = c.google_sub
  WHERE g.status = 'ok' AND g.refresh_token IS NOT NULL AND COALESCE(c.planned_at, 0) < ?
    AND EXISTS (SELECT 1 FROM watches w WHERE w.google_sub = c.google_sub AND w.calendar_id = c.calendar_id AND w.status = 'live')
  ORDER BY COALESCE(c.planned_at, 0) LIMIT ?`;

const googleConcurrency = (deps) =>
  clampConcurrency(deps.config?.eventGoogleConcurrency ?? deps.config?.jobGoogleConcurrency, DEFAULT_GOOGLE_CONCURRENCY, MAX_GOOGLE_CONCURRENCY);

const watchKey = (row) => `${row.sub}\0${row.calendar_id}`;

function groupBy(rows, keyOf) {
  const grouped = new Map();
  for (const row of rows) {
    const key = keyOf(row);
    let list = grouped.get(key);
    if (!list) {
      list = [];
      grouped.set(key, list);
    }
    list.push(row);
  }
  return grouped;
}

async function runPlanAhead(deps, vault, row, t) {
  const { db } = deps;
  try {
    await db.run("UPDATE calendar_sync SET planned_at = ? WHERE google_sub = ? AND calendar_id = ?", t, row.sub, row.calendar_id);
  } catch (error) {
    console.log(`alerts: plan ahead failed (${error.name} ${error.status ?? ""})`);
    return 0;
  }
  try {
    const access = await accessToken(deps, vault, row);
    const page = await deps.google.listEvents(access, row.calendar_id, { timeMin: new Date(t).toISOString(), timeMax: new Date(t + READ_AHEAD).toISOString() });
    const { leads, timeZone } = await alertSettings(db, row.account_id);
    const eligible = sortAndCapEvents(page.events).filter((event) => {
      if (!event?.id) return false;
      const updated = Date.parse(event.updated ?? "");
      return !(Number.isFinite(updated) && updated > Number(row.read_at));
    });
    const previousById = eligible.length
      ? await loadEventStates(db, row.sub, row.calendar_id, [...new Set(eligible.map((event) => event.id))])
      : new Map();
    const alertsToUpsert = new Map();
    const eventStatesToInsert = new Map();
    for (const event of eligible) {
      const previous = previousById.get(event.id) ?? null;
      const d = decide({ event, calendarId: row.calendar_id, selfEmail: row.email, now: t, leads, timeZone, previous, baseline: true });
      for (const a of withinMonth(d.alerts, t)) {
        if (a.kind === "lead") alertsToUpsert.set(a.id, [a.id, event.id, a.kind, a.dueAt, a.title, a.body]);
      }
      if (!previous && d.state) {
        previousById.set(event.id, d.state);
        eventStatesToInsert.set(event.id, [event.id, d.state.start_at ?? null, d.state.end_at ?? null, d.state.status, d.state.response ?? null, d.state.title_hash]);
      }
    }
    const statements = [];
    for (const part of chunks([...alertsToUpsert.values()], WRITE_CHUNK)) {
      statements.push({ sql: UPSERT_ALERTS_BATCH, params: [row.account_id, row.sub, row.calendar_id, t, JSON.stringify(part)] });
    }
    for (const part of chunks([...eventStatesToInsert.values()], WRITE_CHUNK)) {
      statements.push({ sql: INSERT_EVENT_STATE_IGNORE_BATCH, params: [row.sub, row.calendar_id, t, JSON.stringify(part)] });
    }
    statements.push({ sql: "UPDATE calendar_sync SET planned_at = ? WHERE google_sub = ? AND calendar_id = ?", params: [t, row.sub, row.calendar_id] });
    await flushBatch(db, statements);
    return 1;
  } catch (error) {
    console.log(`alerts: plan ahead failed (${error.name} ${error.status ?? ""})`);
    try {
      await db.run("UPDATE calendar_sync SET planned_at = ? WHERE google_sub = ? AND calendar_id = ?", t - PLAN_EVERY + PLAN_RETRY, row.sub, row.calendar_id);
    } catch { }
    return 0;
  }
}

export async function planAhead(deps, seen = new Set()) {
  const { db, now } = deps;
  const t = now();
  const due = await db.all(PLAN_AHEAD_SQL, t - PLAN_EVERY, PLANS_PER_RUN);
  if (!due.length) return 0;
  const tasks = [];
  for (const row of due) {
    const key = watchKey(row);
    if (seen.has(key)) continue;
    seen.add(key);
    tasks.push(row);
  }
  if (!tasks.length) return 0;
  const vault = createVault(deps.config.tokenKey, deps.random);
  let planned = 0;
  await runPool(groupBy(tasks, (row) => row.sub), googleConcurrency(deps), async ([, rows]) => {
    for (const row of rows) {
      const done = await runPlanAhead(deps, vault, row, t);
      planned += done;
    }
  });
  return planned;
}

export async function sendAlert(deps, id) {
  const { db, now } = deps;
  const claimed = await db.run("UPDATE alerts SET status = 'sent', sent_at = ? WHERE id = ? AND status = 'pending'", now(), id);
  if (!claimed.changes) return 0;
  const alert = await db.first("SELECT a.*, g.email FROM alerts a JOIN google_links g ON g.sub = a.google_sub WHERE a.id = ?", id);
  if (!alert) return 0;
  const preferences = await deps.spaces.get(personalSpace(alert.account_id)).read("core.smartSettings", "smart-settings");
  if (!calendarNotifies(preferences, alert.calendar_id)) return 0;
  const devices = await ringingDevices(db, alert, preferences);
  const payload = alertPayload({ id: alert.id, kind: alert.kind, title: alert.title, body: alert.body },
    { calendarId: alert.calendar_id, eventId: alert.event_id, email: alert.email });
  const outcomes = await Promise.all(devices.map(async (d) => {
    try {
      const answer = await deps.apns.send({ token: d.push_token, env: d.push_env, topic: d.bundle, payload, collapseId: collapseId(id), pushType: "alert", priority: 10 });
      const gone = answer.status === 410 || (answer.status === 400 && (answer.reason === "BadDeviceToken" || answer.reason === "DeviceTokenNotForTopic"));
      if (gone) await db.run("UPDATE devices SET push_token = NULL WHERE id = ? AND push_token = ?", d.id, d.push_token);
      return `${d.platform} ${answer.status}${answer.reason ? ` ${answer.reason}` : ""}`;
    } catch (error) { return `${d.platform} failed ${error.name}`; }
  }));
  console.log(`alert: ${alert.kind} to ${devices.length} device(s): ${outcomes.join(", ") || "none"}`);
  return devices.length;
}

const lead = (id) => id.slice(id.lastIndexOf("|") + 1);
const eventOf = (id) => id.slice(0, id.lastIndexOf("|"));
const plainTitle = (s) => String(s ?? "").toLowerCase().replace(/\s+/g, " ").trim();
const sameMeeting = (a, b) => lead(a.id) === lead(b.id) && plainTitle(a.title) === plainTitle(b.title);
const parsed = (json) => { try { const v = JSON.parse(json ?? "null"); return Array.isArray(v) ? v : null; } catch { return null; } };

async function ringingDevices(db, alert, preferences) {
  const devices = await db.all(
    `SELECT id, platform, push_token, push_env, bundle, alert_calendars, quiet_events FROM devices
     WHERE account_id = ? AND push_token IS NOT NULL AND alerts_at IS NOT NULL AND alert_calendars IS NOT NULL`, alert.account_id);
  if (!devices.length) return [];
  const held = await db.all(
    `SELECT h.device_id, h.alert_id AS id, a.due_at, a.title FROM held_alerts h JOIN devices d ON d.id = h.device_id
     LEFT JOIN alerts a ON a.id = h.alert_id WHERE d.account_id = ?`, alert.account_id);
  const rung = alert.kind !== "lead" ? [] : (await db.all(
    "SELECT id, calendar_id, title FROM alerts WHERE account_id = ? AND kind = 'lead' AND due_at = ? AND status IN ('sent', 'cleared') AND id <> ?",
    alert.account_id, alert.due_at, alert.id)).filter((t) => sameMeeting(t, alert));
  return devices.filter((d) => {
    const calendars = (parsed(d.alert_calendars) ?? []).filter(id => calendarNotifies(preferences, id));
    if (!calendars.includes(alert.calendar_id)) return false;
    if ((parsed(d.quiet_events) ?? []).includes(eventOf(alert.id))) return false;
    if (rung.some((t) => calendars.includes(t.calendar_id))) return false;
    return !held.some((h) => h.device_id === d.id
      && (h.id === alert.id || (alert.kind === "lead" && Number(h.due_at) === Number(alert.due_at) && sameMeeting(h, alert))));
  });
}

export async function clearAlert(deps, account, id, fromDevice) {
  const { db, now } = deps;
  const changed = await db.run(
    "UPDATE alerts SET status = 'cleared', cleared_at = ? WHERE id = ? AND account_id = ? AND status IN ('pending', 'sent')", now(), id, account);
  const devices = await db.all(
    `SELECT id, platform, push_token, push_env, bundle FROM devices
     WHERE account_id = ? AND push_token IS NOT NULL AND alerts_at IS NOT NULL AND alert_calendars IS NOT NULL AND id <> ?`, account, fromDevice ?? "");
  await Promise.all(devices.map(async (d) => {
    try {
      await deps.apns.send({ token: d.push_token, env: d.push_env, topic: d.bundle, payload: clearPayload(id), collapseId: collapseId(`clear ${id}`) });
    } catch (error) { console.log(`alert-clear: failed (${error.name})`); }
  }));
  return { cleared: Boolean(changed.changes), told: devices.length };
}

export const DUE_ALERT_ACCOUNTS = `SELECT DISTINCT account_id FROM alerts INDEXED BY alerts_pending_account
  WHERE account_id>? AND status='pending' AND due_at<=? ORDER BY account_id LIMIT ?`;
export const DUE_ACCOUNT_ALERTS = `SELECT account.value AS account_id,
    (SELECT json_group_array(json_array(id,due_at)) FROM
      (SELECT id,due_at FROM alerts WHERE account_id=account.value AND status='pending' AND due_at<=? ORDER BY due_at,id LIMIT ?)) AS items
  FROM json_each(?) account ORDER BY account.key`;

export async function dispatchAlerts(deps, sleep = (ms) => new Promise((r) => setTimeout(r, ms))) {
  const { db, now } = deps;
  const t = now();
  const until = t + DISPATCH_WINDOW;
  const accounts = await jobAccounts(db, "alerts", ALERTS_PER_RUN,
    (after, limit) => db.all(DUE_ALERT_ACCOUNTS, after, until, limit));
  const due = [];
  const accountsPerPage = Math.ceil(ALERTS_PER_RUN / ALERTS_PER_ACCOUNT);
  let lastAccount;
  for (let i = 0; i < accounts.length && due.length < ALERTS_PER_RUN; i += accountsPerPage) {
    const page = await db.all(DUE_ACCOUNT_ALERTS, until, ALERTS_PER_ACCOUNT, JSON.stringify(accounts.slice(i, i + accountsPerPage)));
    for (const row of page) {
      lastAccount = row.account_id;
      for (const [id, due_at] of JSON.parse(row.items).slice(0, ALERTS_PER_RUN - due.length)) {
        due.push({ id, due_at, account_id: row.account_id });
      }
      if (due.length === ALERTS_PER_RUN) break;
    }
  }
  await advanceJobCursor(db, "alerts", lastAccount);
  due.sort((a, b) => a.due_at - b.due_at || a.id.localeCompare(b.id));
  const concurrency = googleConcurrency(deps);
  let sent = 0;
  let cursor = 0;
  while (cursor < due.length) {
    const firstDue = Number(due[cursor].due_at);
    const wait = firstDue - now();
    if (wait > 0) await sleep(wait);
    const readyAt = now();
    const group = [];
    while (cursor < due.length && (Number(due[cursor].due_at) <= readyAt || Number(due[cursor].due_at) === firstDue)) {
      group.push(due[cursor++]);
    }
    await runPool(groupBy(group, (row) => row.account_id), concurrency, async ([, rows]) => {
      for (const row of rows) {
        try {
          if ((await sendAlert(deps, row.id)) >= 0) sent++;
        } catch (error) {
          console.log(`alert: dispatch failed (${error.name})`);
        }
      }
    });
  }
  const [swept] = await db.batch([
    { sql: "DELETE FROM alerts WHERE status IN ('sent', 'cleared') AND COALESCE(cleared_at, sent_at, created_at) < ?", params: [t - KEEP_DONE] },
    { sql: "DELETE FROM alerts WHERE status = 'pending' AND kind = 'lead' AND due_at > ?", params: [t + READ_AHEAD] },
    { sql: "DELETE FROM held_alerts WHERE device_id NOT IN (SELECT id FROM devices)", params: [] },
  ]);
  const { first, dirty, planned } = await syncWatches(deps);
  return { due: due.length, sent, swept: swept?.changes ?? 0, first, dirty, planned };
}

const DIRTY_READS_PER_RUN = 10;
export const DIRTY_READS_SQL = `SELECT w.channel_id, g.sub, g.account_id, g.email, g.refresh_token, g.status, w.calendar_id
  FROM watches w JOIN google_links g ON g.sub = w.google_sub
  WHERE w.status = 'live' AND w.dirty_at IS NOT NULL AND g.status = 'ok' AND g.refresh_token IS NOT NULL
  ORDER BY w.dirty_at LIMIT ?`;
export const DIRTY_CLEANUP_SQL = "UPDATE watches SET dirty_at = NULL WHERE dirty_at IS NOT NULL AND dirty_at < ?";

async function runDirtyRead(deps, vault, row) {
  let claimed;
  try {
    claimed = await deps.db.run("UPDATE watches SET dirty_at = NULL WHERE channel_id = ? AND dirty_at IS NOT NULL", row.channel_id);
  } catch (error) {
    console.log(`alerts: dirty read failed (${error.name} ${error.status ?? ""})`);
    return 0;
  }
  if (!claimed.changes) return 0;
  try {
    const r = await syncCalendar(deps, vault, row, row.calendar_id);
    return r.skipped ? 0 : 1;
  } catch (error) {
    console.log(`alerts: dirty read failed (${error.name} ${error.status ?? ""})`);
    try {
      await deps.db.run("UPDATE watches SET dirty_at = COALESCE(dirty_at, ?) WHERE channel_id = ?", deps.now(), row.channel_id);
    } catch { }
    return 0;
  }
}

export async function dirtyReads(deps, seen = new Set()) {
  const marked = await deps.db.all(DIRTY_READS_SQL, DIRTY_READS_PER_RUN);
  if (!marked.length) {
    await deps.db.run(DIRTY_CLEANUP_SQL, deps.now() - 24 * 60 * 60 * 1000);
    return 0;
  }
  const tasks = [];
  for (const row of marked) {
    const key = watchKey(row);
    if (seen.has(key)) continue;
    seen.add(key);
    tasks.push(row);
  }
  if (!tasks.length) return 0;
  const vault = createVault(deps.config.tokenKey, deps.random);
  let read = 0;
  await runPool(groupBy(tasks, (row) => row.sub), googleConcurrency(deps), async ([, rows]) => {
    for (const row of rows) {
      const done = await runDirtyRead(deps, vault, row);
      read += done;
    }
  });
  return read;
}

const FIRST_READS_PER_RUN = 5;
export const FIRST_READS_SQL = `SELECT g.sub, g.account_id, g.email, g.refresh_token, g.status, w.calendar_id
  FROM watches w JOIN google_links g ON g.sub = w.google_sub
  WHERE w.status = 'live' AND w.first_read_pending = 1 AND g.status = 'ok' AND g.refresh_token IS NOT NULL
  ORDER BY w.created_at, w.channel_id LIMIT ?`;

async function runFirstRead(deps, vault, row) {
  try {
    const r = await syncCalendar(deps, vault, row, row.calendar_id);
    return r.skipped ? 0 : 1;
  } catch (error) {
    console.log(`alerts: first read failed (${error.name} ${error.status ?? ""})`);
    return 0;
  }
}

export async function firstReads(deps, seen = new Set()) {
  const unread = await deps.db.all(FIRST_READS_SQL, FIRST_READS_PER_RUN);
  if (!unread.length) return 0;
  const tasks = [];
  for (const row of unread) {
    const key = watchKey(row);
    if (seen.has(key)) continue;
    seen.add(key);
    tasks.push(row);
  }
  if (!tasks.length) return 0;
  const vault = createVault(deps.config.tokenKey, deps.random);
  let read = 0;
  await runPool(groupBy(tasks, (row) => row.sub), googleConcurrency(deps), async ([, rows]) => {
    for (const row of rows) {
      const done = await runFirstRead(deps, vault, row);
      read += done;
    }
  });
  return read;
}

async function syncWatches(deps) {
  const { db, now } = deps;
  const planNow = now();
  const [unread, marked, duePlan] = await Promise.all([
    db.all(FIRST_READS_SQL, FIRST_READS_PER_RUN),
    db.all(DIRTY_READS_SQL, DIRTY_READS_PER_RUN),
    db.all(PLAN_AHEAD_SQL, planNow - PLAN_EVERY, PLANS_PER_RUN),
  ]);
  const cleanup = marked.length
    ? Promise.resolve()
    : db.run(DIRTY_CLEANUP_SQL, now() - 24 * 60 * 60 * 1000);
  const seen = new Set();
  const tasks = [];
  const enqueue = (kind, rows) => {
    for (const row of rows) {
      const key = watchKey(row);
      if (seen.has(key)) continue;
      seen.add(key);
      tasks.push({ kind, row });
    }
  };
  enqueue("first", unread);
  enqueue("dirty", marked);
  enqueue("plan", duePlan);
  const counts = { first: 0, dirty: 0, planned: 0 };
  if (tasks.length) {
    const vault = createVault(deps.config.tokenKey, deps.random);
    await runPool(groupBy(tasks, (task) => task.row.sub), googleConcurrency(deps), async ([, group]) => {
      for (const { kind, row } of group) {
        if (kind === "first") {
          const done = await runFirstRead(deps, vault, row);
          counts.first += done;
        } else if (kind === "dirty") {
          const done = await runDirtyRead(deps, vault, row);
          counts.dirty += done;
        } else {
          const done = await runPlanAhead(deps, vault, row, planNow);
          counts.planned += done;
        }
      }
    });
  }
  await cleanup;
  return counts;
}
