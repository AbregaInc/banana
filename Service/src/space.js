
import { prepareBudget, advanceBudget, blobFits, spaceLimits } from "./space-budget.js";
import { prepareSnapshotBudget, snapshotBudget, snapshotUsage } from "./space-snapshots.js";
const DEFAULT_LIMITS = spaceLimits();
export const UPLOAD_LEASE = 15 * 60 * 1000;

import { WEB_STATUS_TYPES } from "./web-types.js";
import { calendarInfoID } from "./calendar-preferences.js";
import { CATALOG, T2_TYPES } from "./catalog.js";

export const PAGE_RECORDS = 1000;
export const PAGE_BYTES = 4 * 1024 * 1024;
export const MOST_FIELD_BYTES = 256 * 1024;
export const MOST_AHEAD = 5 * 60 * 1000;
const HLC = /^\d{13}\.[0-9a-f]{4}\.[A-Za-z0-9_-]{1,64}$/;
const SHA = /^[0-9a-f]{64}$/;
const encoder = new TextEncoder();
const WEB_DATED_LIST = ['food.meal', 'podcast.listen', 'notes.voiceNote'];
const WEB_DATED_TYPES = "('food.meal','podcast.listen','notes.voiceNote')";
const webNumber = key => `CAST(COALESCE(json_extract(fields,'$.v.${key}'),json_extract(fields,'$.${key}'),0) AS REAL)`;
const WEB_DATE = `CASE WHEN type='notes.voiceNote' THEN ${webNumber('createdAt')} ELSE ${webNumber('date')} END`;
const WEB_DATE_HAS_NUMBER = `CASE WHEN type='notes.voiceNote' THEN COALESCE(json_type(fields,'$.v.createdAt'),json_type(fields,'$.createdAt')) ELSE COALESCE(json_type(fields,'$.v.date'),json_type(fields,'$.date')) END IN ('integer','real')`;
const WEB_OVERRIDE_DAY = `COALESCE(CASE WHEN length(json_extract(fields,'$.v.day'))=10 THEN json_extract(fields,'$.v.day') WHEN length(json_extract(fields,'$.v.day'))=8 THEN substr(json_extract(fields,'$.v.day'),1,4)||'-'||substr(json_extract(fields,'$.v.day'),5,2)||'-'||substr(json_extract(fields,'$.v.day'),7,2) END,CASE WHEN length(json_extract(fields,'$.day'))=10 THEN json_extract(fields,'$.day') WHEN length(json_extract(fields,'$.day'))=8 THEN substr(json_extract(fields,'$.day'),1,4)||'-'||substr(json_extract(fields,'$.day'),5,2)||'-'||substr(json_extract(fields,'$.day'),7,2) END,CASE WHEN length(id)>=11 AND substr(id,-11,1)='|' THEN substr(id,-10) END)`;
const DOSE_DAY_RAW = "COALESCE(json_extract(fields,'$.v.day'),json_extract(fields,'$.day'))";
const DOSE_DAY_TYPE = "COALESCE(json_type(fields,'$.v.day'),json_type(fields,'$.day'))";
const WEB_DOSE_DAY = `CASE WHEN ${DOSE_DAY_TYPE}='text' AND ${DOSE_DAY_RAW} GLOB '[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]' THEN substr(${DOSE_DAY_RAW},1,4)||'-'||substr(${DOSE_DAY_RAW},5,2)||'-'||substr(${DOSE_DAY_RAW},7,2) END`;
const DOSE_DATE_HAS_NUMBER = "COALESCE(json_type(fields,'$.v.date'),json_type(fields,'$.date')) IN ('integer','real')";
const VISIBLE_SQL = "(deleted IS NULL OR EXISTS (SELECT 1 FROM json_each(records.clocks) WHERE value >= records.deleted))";

const SCHEMA = [
  `CREATE TABLE IF NOT EXISTS records (type TEXT NOT NULL, id TEXT NOT NULL, fields TEXT NOT NULL, clocks TEXT NOT NULL,
     deleted TEXT, seq INTEGER NOT NULL, PRIMARY KEY (type, id))`,
  "CREATE INDEX IF NOT EXISTS records_seq ON records (seq)",
  `CREATE INDEX IF NOT EXISTS records_web_date ON records (type, (${WEB_DATE}) DESC, id) WHERE type IN ${WEB_DATED_TYPES}`,
  `CREATE INDEX IF NOT EXISTS records_web_override_day ON records (type, (${WEB_OVERRIDE_DAY}), id) WHERE type = 'plan.override'`,
  `CREATE INDEX IF NOT EXISTS records_web_dose_day ON records (type, (${WEB_DOSE_DAY}), id) WHERE type = 'food.dose' AND (${WEB_DOSE_DAY}) IS NOT NULL`,
  `CREATE INDEX IF NOT EXISTS records_web_dose_date ON records (type, (${webNumber('date')}) DESC, id) WHERE type = 'food.dose' AND (${WEB_DOSE_DAY}) IS NULL`,
  `CREATE TABLE IF NOT EXISTS history (seq INTEGER NOT NULL, type TEXT NOT NULL, id TEXT NOT NULL, device TEXT NOT NULL,
     at INTEGER NOT NULL, before TEXT, after TEXT NOT NULL)`,
  "CREATE INDEX IF NOT EXISTS history_seq ON history (seq)",
  "CREATE INDEX IF NOT EXISTS history_type ON history (type)",
  "CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)",
  "CREATE TABLE IF NOT EXISTS blobs (sha TEXT PRIMARY KEY, size INTEGER NOT NULL, at INTEGER NOT NULL, type TEXT NOT NULL, tier TEXT NOT NULL)",
  "CREATE TABLE IF NOT EXISTS consent (kind TEXT PRIMARY KEY, version TEXT NOT NULL, at INTEGER NOT NULL, device TEXT)",
  "CREATE TABLE IF NOT EXISTS blob_refs (sha TEXT NOT NULL, type TEXT NOT NULL, id TEXT NOT NULL, seq INTEGER NOT NULL)",
  "CREATE INDEX IF NOT EXISTS blob_refs_sha ON blob_refs (sha)",
  "CREATE INDEX IF NOT EXISTS blob_refs_type ON blob_refs (type)",
  "CREATE TABLE IF NOT EXISTS trash (sha TEXT PRIMARY KEY)",
  "CREATE TABLE IF NOT EXISTS trashed (sha TEXT PRIMARY KEY)",
];

export class SpaceClosed extends Error { constructor() { super("space closed"); this.name = "SpaceClosed"; } }

const prepared = new WeakSet();
function ready(port) {
  if (prepared.has(port)) return;
  port.transaction(() => {
    for (const sql of SCHEMA) port.exec(sql);
    port.exec("CREATE INDEX IF NOT EXISTS blobs_age ON blobs(at,sha)");
    prepareBudget(port);
    prepareSnapshotBudget(port);
  });
  prepared.add(port);
}
export const reset = (port) => { prepared.delete(port); };

const hasSurrogates = /[\uD800-\uDFFF]/;
export function compareText(a, b) {
  if (!hasSurrogates.test(a) && !hasSurrogates.test(b)) return a < b ? -1 : a > b ? 1 : 0;
  const x = [...a], y = [...b];
  for (let i = 0; i < Math.min(x.length, y.length); i++) {
    const d = x[i].codePointAt(0) - y[i].codePointAt(0);
    if (d) return d < 0 ? -1 : 1;
  }
  return x.length - y.length < 0 ? -1 : x.length > y.length ? 1 : 0;
}

function sorted(value) {
  if (Array.isArray(value)) return value.map(sorted);
  if (value && typeof value === "object") {
    const out = Object.create(null);
    for (const k of Object.keys(value).sort(compareText)) out[k] = sorted(value[k]);
    return out;
  }
  return value;
}
export const canonical = (value) => JSON.stringify(sorted(value));

export function compareValues(a, b) {
  if (a === null || b === null || a === undefined || b === undefined) return (a ?? null) === (b ?? null) ? 0 : (a ?? null) === null ? -1 : 1;
  return compareText(canonical(a), canonical(b));
}

const own = (o, k) => Object.prototype.hasOwnProperty.call(o, k);

export function merge(state, change, mode = "field") {
  const out = { fields: { ...(state?.fields ?? {}) }, clocks: { ...(state?.clocks ?? {}) }, deleted: state?.deleted ?? null };
  const locked = mode === "append" && Object.keys(out.fields).length > 0;
  if (!locked) {
    for (const [k, value] of Object.entries(change.set ?? {})) {
      const clock = change.clocks[k];
      const held = own(out.clocks, k) ? out.clocks[k] : undefined;
      if (held === undefined || clock > held || (clock === held && compareValues(value, out.fields[k]) > 0)) {
        out.fields[k] = value;
        out.clocks[k] = clock;
      }
    }
  }
  const del = change.delete ?? null;
  if (del !== null && (out.deleted === null || del > out.deleted)) out.deleted = del;
  return out;
}

export const visible = (state) => state.deleted === null || Object.values(state.clocks).some((c) => c >= state.deleted);

const meta = (port, key) => port.exec("SELECT value FROM meta WHERE key = ?", key)[0]?.value ?? null;
const setMeta = (port, key, value) =>
  port.exec("INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value", key, String(value));
function cachedCounts(port, expectedHead) {
  const cached = meta(port, "counts");
  if (!cached) return null;
  try {
    const c = JSON.parse(cached);
    if (c && c.head === String(expectedHead) && c.counts && typeof c.counts === "object" && !Array.isArray(c.counts)) return c.counts;
  } catch { }
  return null;
}
const parseRecord = (row) => row && { fields: JSON.parse(row.fields), clocks: JSON.parse(row.clocks), deleted: row.deleted ?? null };
const isBlobRef = (v) => v !== null && typeof v === "object" && !Array.isArray(v) && own(v, "$blob");
const bytes = (text) => encoder.encode(text).length;

function* jsonBatches(rows) {
  let chunk = [];
  let size = 2;
  for (const row of rows) {
    const text = JSON.stringify(row);
    const length = bytes(text);
    if (chunk.length && size + length + 1 > 4 * MOST_FIELD_BYTES) {
      yield "[" + chunk.join(",") + "]";
      chunk = [];
      size = 2;
    }
    size += length + (chunk.length ? 1 : 0);
    chunk.push(text);
  }
  if (chunk.length) yield "[" + chunk.join(",") + "]";
}


function refsIn(fields, into) {
  for (const v of Object.values(fields ?? {})) if (isBlobRef(v) && typeof v.$blob === "string") into.add(v.$blob);
  return into;
}

function consentsOf(port) {
  return { health: port.exec("SELECT 1 AS x FROM consent WHERE kind = 'health'").length > 0 };
}

function check(raw, platform, consents) {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return { reason: "bad" };
  const entry = CATALOG.get(raw.type);
  if (!entry) return { reason: "unknown_type" };
  if (typeof raw.id !== "string" || !raw.id || raw.id.length > 200) return { reason: "bad" };
  const set = raw.set ?? {};
  const clocks = raw.clocks ?? {};
  const del = raw.delete ?? null;
  const plain = (o) => o && typeof o === "object" && !Array.isArray(o);
  if (!plain(set) || !plain(clocks)) return { reason: "bad" };
  const keys = Object.keys(set);
  if (keys.some((k) => !k || k.length > 200 || k === "__proto__" || typeof clocks[k] !== "string" || !HLC.test(clocks[k]))) return { reason: "bad" };
  if (Object.keys(clocks).some((k) => !own(set, k))) return { reason: "bad" };
  if (del !== null && (typeof del !== "string" || !HLC.test(del))) return { reason: "bad" };
  if (entry.merge === "whole" && keys.some((k) => k !== "v")) return { reason: "bad" };
  for (const k of keys) if (isBlobRef(set[k]) && (typeof set[k].$blob !== "string" || !SHA.test(set[k].$blob))) return { reason: "bad" };
  if (entry.writers === "hub" && platform !== "iphone") return { reason: "hub_only" };
  if (entry.tier === "T2" && !consents.health) return { reason: "consent" };
  return { entry, change: { set, clocks: Object.fromEntries(keys.map((k) => [k, clocks[k]])), delete: del } };
}

function delta(before, after) {
  const b = { fields: {}, clocks: {} };
  const a = { fields: {}, clocks: {} };
  let any = false;
  for (const k of Object.keys(after.clocks)) {
    const had = before !== null && own(before.clocks, k);
    if (had && before.clocks[k] === after.clocks[k] && canonical(before.fields[k]) === canonical(after.fields[k])) continue;
    any = true;
    if (had) { b.fields[k] = before.fields[k]; b.clocks[k] = before.clocks[k]; }
    a.fields[k] = after.fields[k];
    a.clocks[k] = after.clocks[k];
  }
  if ((before?.deleted ?? null) !== after.deleted) { any = true; b.deleted = before?.deleted ?? null; a.deleted = after.deleted; }
  return any ? { before: before === null ? null : b, after: a } : null;
}

function dayOf(entry, fields) {
  const v = entry.day ? fields[entry.day] : undefined;
  if (typeof v === "number" && Number.isFinite(v)) return new Date(v).toISOString().slice(0, 10);
  if (typeof v === "string" && /^\d{4}-\d{2}-\d{2}/.test(v)) return v.slice(0, 10);
  return null;
}

const newEpoch = () => Array.from(crypto.getRandomValues(new Uint8Array(12)), (b) => b.toString(16).padStart(2, "0")).join("");
function epochOf(port) {
  let epoch = meta(port, "epoch");
  if (epoch === null) { epoch = newEpoch(); setMeta(port, "epoch", epoch); }
  return epoch;
}

const tooFar = (clock, most) => clock !== null && Number(clock.slice(0, 13)) > most;


function capacityBands(history, snapshots, limits) {
  const band = n => n >= 1 ? 100 : n >= 0.9 ? 90 : n >= 0.75 ? 75 : 0;
  return {
    history: band(Math.max(history.edits / limits.historyCount, history.edit_bytes / limits.historyBytes)),
    snapshots: band(snapshots?.fraction() ?? 0),
  };
}

export function sync(port, { device, platform, since = 0, changes = [], now, space, pageRecords = PAGE_RECORDS, pageBytes = PAGE_BYTES, limits = DEFAULT_LIMITS }) {
  ready(port);
  return port.transaction(() => {
    if (meta(port, "wiping") !== null) throw new SpaceClosed();
    const consents = consentsOf(port);
    const epoch = epochOf(port);
    const startHead = Number(meta(port, "head") ?? 0);
    const startHlc = meta(port, "hlc") ?? "";
    let head = startHead, hlc = startHlc;
    const webRevisionUpdates = new Map();
    const countDeltas = new Map();
    const most = now + MOST_AHEAD;
    const applied = [], rejected = [], accepted = [];
    let trashed = 0;
    const budgetReady = !changes.length || advanceBudget(port);
    const budget = changes.length ? port.exec("SELECT edits,edit_bytes FROM space_usage WHERE singleton=1")[0] : null;

    const prepared = [];
    const wantedKeys = new Map();
    const wantedBlobs = new Set();
    let hasLatestKeep = false;
    const snapshots = snapshotBudget(port, limits.snapshots, changes, startHead);
    const initialBands = budget && capacityBands(budget, snapshots, limits);
    for (const raw of changes) {
      const checked = check(raw, platform, consents);
      const key = { type: typeof raw?.type === "string" ? raw.type : null, id: typeof raw?.id === "string" ? raw.id : null };
      if (checked.reason) { prepared.push({ key, reason: checked.reason }); continue; }
      const { entry, change } = checked;
      if (Object.values(change.clocks).some((c) => tooFar(c, most)) || tooFar(change.delete, most)) {
        prepared.push({ key, reason: "clock" });
        continue;
      }
      const recordKey = `${key.type}\0${key.id}`;
      const named = [...refsIn(change.set, new Set())];
      if (!wantedKeys.has(recordKey)) wantedKeys.set(recordKey, [key.type, key.id]);
      for (const sha of named) wantedBlobs.add(sha);
      if (entry.keep === "latest") hasLatestKeep = true;
      prepared.push({ key, recordKey, entry, change, named });
    }

    const recordMap = new Map();
    for (const batch of jsonBatches(wantedKeys.values())) {
      const rows = port.exec(
        `SELECT r.type, r.id, r.fields, r.clocks, r.deleted, r.seq
         FROM json_each(?) j
         JOIN records r ON r.type = json_extract(j.value, '$[0]') AND r.id = json_extract(j.value, '$[1]')`,
        batch,
      );
      for (const row of rows) {
        const recordKey = `${row.type}\0${row.id}`;
        snapshots?.observe(recordKey, row);
        recordMap.set(recordKey, parseRecord(row));
      }
    }

    const candidateLatestShas = new Set();
    if (hasLatestKeep) {
      for (const item of prepared) {
        if (item.reason || item.entry.keep !== "latest") continue;
        for (const sha of item.named) candidateLatestShas.add(sha);
        const existing = recordMap.get(item.recordKey);
        if (existing) {
          for (const sha of refsIn(existing.fields, new Set())) {
            candidateLatestShas.add(sha);
            wantedBlobs.add(sha);
          }
        }
      }
    }

    const existingBlobs = new Set();
    for (const batch of jsonBatches(wantedBlobs)) {
      const rows = port.exec(
        "SELECT b.sha FROM json_each(?) j JOIN blobs b ON b.sha = j.value",
        batch,
      );
      for (const row of rows) existingBlobs.add(row.sha);
    }

    const blobOwners = new Map();
    for (const batch of jsonBatches(candidateLatestShas)) {
      const rows = port.exec(
        "SELECT r.sha, r.type, r.id FROM json_each(?) j JOIN blob_refs r ON r.sha = j.value",
        batch,
      );
      for (const row of rows) {
        let owners = blobOwners.get(row.sha);
        if (!owners) { owners = new Set(); blobOwners.set(row.sha, owners); }
        owners.add(`${row.type}\0${row.id}`);
      }
    }

    const pendingRecords = new Map();
    const pendingHistory = [];
    const pendingBlobRefs = [];
    const removedBlobRefs = new Map();
    const deletedBlobRefSeq = new Map();
    const blobsToDelete = new Set();

    for (const item of prepared) {
      if (item.reason) { rejected.push({ ...item.key, reason: item.reason }); continue; }
      const { key, recordKey, entry, change, named } = item;
      if (named.some((sha) => !existingBlobs.has(sha))) { rejected.push({ ...key, reason: "blob_missing" }); continue; }

      const before = recordMap.get(recordKey) ?? null;
      const after = merge(before, change, entry.merge);
      const fieldsText = canonical(after.fields);
      if (bytes(fieldsText) > MOST_FIELD_BYTES) { rejected.push({ ...key, reason: "too_large" }); continue; }
      const d = delta(before, after);
      if (d) {
        const beforeVisible = Boolean(before && visible(before));
        const afterVisible = visible(after);
        const removing = beforeVisible && !afterVisible && !Object.keys(change.set).length;
        const clocksText = canonical(after.clocks);
        if (snapshots?.includes(key.type)) {
          if (!snapshots.accept(recordKey, key.type, key.id, fieldsText, clocksText, removing)) {
            rejected.push({ ...key, reason: "storage_limit", budget: "snapshot" });
            continue;
          }
        } else {
          if (!removing && !budgetReady) {
            rejected.push({ ...key, reason: "budget_initializing" });
            continue;
          }
          const previous = d.before === null ? null : canonical(d.before);
          const current = canonical(d.after);
          const cost = 32 + bytes(key.type) + bytes(key.id) + bytes(String(device)) + bytes(previous ?? "") + bytes(current);
          if (!removing && (budget.edits >= limits.historyCount || budget.edit_bytes + cost > limits.historyBytes)) {
            rejected.push({ ...key, reason: "storage_limit" });
            continue;
          }
          budget.edits++;
          budget.edit_bytes += cost;
          pendingHistory.push([head + 1, key.type, key.id, String(device), now, previous, current]);
        }
        head++;
        if (beforeVisible !== afterVisible) countDeltas.set(key.type, (countDeltas.get(key.type) ?? 0) + (afterVisible ? 1 : -1));
        if (WEB_STATUS_TYPES.has(key.type)) {
          const beforeContent = beforeVisible ? canonical(before.fields) : null;
          const afterContent = afterVisible ? fieldsText : null;
          if (beforeContent !== afterContent) webRevisionUpdates.set(key.type, head);
        }
        recordMap.set(recordKey, after);
        pendingRecords.set(recordKey, [key.type, key.id, fieldsText, clocksText, after.deleted, head]);
        for (const sha of refsIn(d.after.fields, new Set())) {
          pendingBlobRefs.push([sha, key.type, key.id, head]);
          if (candidateLatestShas.has(sha)) {
            let owners = blobOwners.get(sha);
            if (!owners) { owners = new Set(); blobOwners.set(sha, owners); }
            owners.add(recordKey);
          }
        }
        if (entry.keep === "latest" && before) {
          const still = refsIn(after.fields, new Set());
          for (const sha of refsIn(before.fields, new Set())) {
            if (still.has(sha)) continue;
            const refKey = `${sha}\0${recordKey}`;
            removedBlobRefs.set(refKey, [sha, key.type, key.id]);
            deletedBlobRefSeq.set(refKey, head);
            const owners = blobOwners.get(sha);
            owners?.delete(recordKey);
            if (owners && owners.size > 0) continue;
            if (!existingBlobs.has(sha)) continue;
            existingBlobs.delete(sha);
            blobsToDelete.add(sha);
            trashed++;
          }
        }
        for (const c of [...Object.values(change.clocks), change.delete]) if (c !== null && c > hlc) hlc = c;
        const op = before === null ? "create" : beforeVisible && !afterVisible ? "delete" : "update";
        accepted.push(entry.tier === "T2" ? { type: key.type, op }
          : { type: key.type, op, day: dayOf(entry, after.fields), fields: Object.fromEntries(entry.analytics.filter((f) => own(after.fields, f)).map((f) => [f, after.fields[f]])) });
      }
      applied.push({ ...key, clocks: after.clocks, deleted: after.deleted });
    }

    for (const batch of jsonBatches(pendingRecords.values())) {
      port.exec(
        `INSERT INTO records (type, id, fields, clocks, deleted, seq)
         SELECT json_extract(j.value, '$[0]'), json_extract(j.value, '$[1]'), json_extract(j.value, '$[2]'),
                json_extract(j.value, '$[3]'), json_extract(j.value, '$[4]'), json_extract(j.value, '$[5]')
         FROM json_each(?) j
         WHERE true
         ON CONFLICT (type, id) DO UPDATE SET fields = excluded.fields, clocks = excluded.clocks, deleted = excluded.deleted, seq = excluded.seq`,
        batch,
      );
    }
    for (const batch of jsonBatches(pendingHistory)) {
      port.exec(
        `INSERT INTO history (seq, type, id, device, at, before, after)
         SELECT json_extract(j.value, '$[0]'), json_extract(j.value, '$[1]'), json_extract(j.value, '$[2]'),
                json_extract(j.value, '$[3]'), json_extract(j.value, '$[4]'), json_extract(j.value, '$[5]'),
                json_extract(j.value, '$[6]')
         FROM json_each(?) j`,
        batch,
      );
    }
    for (const batch of jsonBatches(removedBlobRefs.values())) {
      port.exec(
        `DELETE FROM blob_refs
         WHERE rowid IN (
           SELECT r.rowid FROM json_each(?) j
           JOIN blob_refs r
             ON r.sha = json_extract(j.value, '$[0]')
            AND +r.type = json_extract(j.value, '$[1]')
            AND r.id = json_extract(j.value, '$[2]')
         )`,
        batch,
      );
    }
    const finalBlobRefs = deletedBlobRefSeq.size
      ? pendingBlobRefs.filter(([sha, type, id, seq]) => seq > (deletedBlobRefSeq.get(`${sha}\0${type}\0${id}`) ?? -1))
      : pendingBlobRefs;
    for (const batch of jsonBatches(finalBlobRefs)) {
      port.exec(
        `INSERT INTO blob_refs (sha, type, id, seq)
         SELECT json_extract(j.value, '$[0]'), json_extract(j.value, '$[1]'), json_extract(j.value, '$[2]'), json_extract(j.value, '$[3]')
         FROM json_each(?) j`,
        batch,
      );
    }
    for (const shasJson of jsonBatches(blobsToDelete)) {
      port.exec("DELETE FROM blobs WHERE sha IN (SELECT value FROM json_each(?))", shasJson);
      port.exec("INSERT OR IGNORE INTO trash (sha) SELECT value FROM json_each(?)", shasJson);
    }
    if (head !== startHead) {
      setMeta(port, "head", head);
      const cached = cachedCounts(port, startHead);
      if (cached) {
        for (const [type, change] of countDeltas) {
          const next = (cached[type] ?? 0) + change;
          if (next > 0) cached[type] = next;
          else delete cached[type];
        }
        setMeta(port, "counts", JSON.stringify({ head: String(head), counts: cached }));
      }
    }
    if (webRevisionUpdates.size) {
      const webRevisions = JSON.parse(meta(port, "web-revisions") ?? "{}");
      for (const [type, seq] of webRevisionUpdates) webRevisions[type] = seq;
      setMeta(port, "web-revisions", JSON.stringify(webRevisions));
    }
    if (hlc !== startHlc) setMeta(port, "hlc", hlc);
    if (space && (trashed || meta(port, "space") === null)) setMeta(port, "space", space);

    const from = Number.isInteger(since) && since >= 0 && since <= head ? since : 0;
    const sizes = port.exec(
      `SELECT seq, length(CAST(fields AS BLOB)) + length(CAST(clocks AS BLOB)) + length(CAST(id AS BLOB)) + length(type) + 64 AS n
       FROM records WHERE seq > ? ORDER BY seq LIMIT ?`, from, pageRecords + 1);
    let last = from, total = 0, count = 0;
    for (const row of sizes) {
      if (count === pageRecords || (count > 0 && total + Number(row.n) > pageBytes)) break;
      total += Number(row.n);
      count++;
      last = Number(row.seq);
    }
    const page = count === 0 ? [] : port.exec(
      "SELECT type, id, fields, clocks, deleted, seq FROM records WHERE seq > ? AND seq <= ? ORDER BY seq", from, last);
    const pressure = [];
    if (initialBands && head !== startHead) {
      const bands = capacityBands(budget, snapshots, limits);
      for (const [pool, percent] of Object.entries(bands)) {
        if (percent > initialBands[pool]) pressure.push({ pool, percent });
      }
    }
    return {
      ...(pressure.length ? { pressure } : {}),
      answer: {
        now, epoch, head, next: last, more: count < sizes.length, applied,
        changes: page.map((r) => ({ type: r.type, id: r.id, ...parseRecord(r), seq: Number(r.seq) })),
        rejected, consents,
      },
      accepted,
      trashed,
    };
  });
}

export function consents(port) {
  ready(port);
  return consentsOf(port);
}

export function hasBlob(port, sha) {
  ready(port);
  return port.exec("SELECT 1 FROM blobs WHERE sha = ?", sha).length > 0;
}

export function reserveBlob(port, sha, size, at, type, space, limits = DEFAULT_LIMITS) {
  ready(port);
  return port.transaction(() => {
    if (meta(port, "wiping") !== null) return { ok: false, reason: "closed" };
    if (CATALOG.get(type)?.tier === "T2" && !consentsOf(port).health) return { ok: false, reason: "consent" };
    if (space && meta(port, "space") !== space) setMeta(port, "space", space);
    if (hasBlob(port, sha)) return { ok: true, lease: null };
    if (!advanceBudget(port)) return { ok: false, reason: "budget_initializing" };
    if (port.exec("SELECT 1 FROM blob_uploads WHERE sha=? AND expires>?", sha, at).length) return { ok: false, reason: "upload_pending" };
    if (!blobFits(port, size, limits, sha)) return { ok: false, reason: "storage_limit" };
    const lease = newEpoch();
    port.exec("DELETE FROM blob_uploads WHERE sha=?", sha);
    port.exec("INSERT INTO blob_uploads(sha, lease, size, expires) VALUES (?,?,?,?)", sha, lease, size, at + UPLOAD_LEASE);
    return { ok: true, lease };
  });
}

export function abandonBlob(port, sha, lease, mayHaveBytes = true) {
  ready(port);
  return port.transaction(() => {
    if (meta(port, "wiping") !== null) return "closed";
    const released = port.exec("DELETE FROM blob_uploads WHERE sha=? AND lease=? RETURNING size", sha, lease);
    if (!mayHaveBytes) return false;
    if (hasBlob(port, sha) || port.exec("SELECT 1 FROM blob_uploads WHERE sha=?", sha).length) return false;
    if (released.length) port.exec("INSERT OR IGNORE INTO recycled_files(sha,size) VALUES(?,?)",sha,released[0].size);
    port.exec("INSERT OR IGNORE INTO trash(sha) VALUES (?)", sha);
    return true;
  });
}

export function recordBlob(port, sha, size, at, type, space = null, limits = DEFAULT_LIMITS, lease = null) {
  ready(port);
  const entry = CATALOG.get(type);
  if (!SHA.test(sha) || !entry) throw new Error("bad blob");
  return port.transaction(() => {
    if (meta(port, "wiping") !== null) return { ok: false, reason: "closed" };
    if (entry.tier === "T2" && !consentsOf(port).health) return { ok: false, reason: "consent" };
    if (lease && !port.exec("SELECT 1 FROM blob_uploads WHERE sha=? AND lease=? AND size=? AND expires>?", sha, lease, size, at).length) {
      return { ok: false, reason: "upload_pending" };
    }
    if (!hasBlob(port, sha)) {
      if (!advanceBudget(port)) return { ok: false, reason: "budget_initializing" };
      if (!blobFits(port, size, limits, sha)) return { ok: false, reason: "storage_limit" };
    }
    if (lease) port.exec("DELETE FROM blob_uploads WHERE sha=? AND lease=?", sha, lease);
    port.exec(`INSERT INTO blobs (sha, size, at, type, tier) VALUES (?, ?, ?, ?, ?)
               ON CONFLICT (sha) DO UPDATE SET tier = CASE WHEN excluded.tier = 'T1' THEN 'T1' ELSE blobs.tier END,
                 at = CASE WHEN EXISTS (SELECT 1 FROM blob_refs r WHERE r.sha = blobs.sha) THEN blobs.at ELSE excluded.at END`,
      sha, Number(size), Number(at), type, entry.tier);
    const restore = port.exec("SELECT sha FROM trash WHERE sha = ? UNION SELECT sha FROM trashed WHERE sha = ?", sha, sha).length > 0;
    port.exec("DELETE FROM trash WHERE sha = ?", sha);
    port.exec("DELETE FROM trashed WHERE sha = ?", sha);
    if (space && meta(port, "space") !== space) setMeta(port, "space", space);
    return { ok: true, restore };
  });
}

export function setConsent(port, kind, { version, at, device = null }) {
  ready(port);
  port.exec(`INSERT INTO consent (kind, version, at, device) VALUES (?, ?, ?, ?)
             ON CONFLICT (kind) DO UPDATE SET version = excluded.version, at = excluded.at, device = excluded.device
               WHERE consent.version <> excluded.version`,
    kind, String(version), Number(at), device);
}

export function withdrawConsent(port, kind, { space } = {}) {
  ready(port);
  return port.transaction(() => {
    port.exec("DELETE FROM consent WHERE kind = ?", kind);
    if (kind !== "health") return { records: 0, blobs: [] };
    if (space) setMeta(port, "space", space);
    const marks = T2_TYPES.map(() => "?").join(", ");
    const candidates = port.exec(
      `SELECT sha FROM blobs WHERE tier = 'T2' UNION SELECT sha FROM blob_refs WHERE type IN (${marks})`, ...T2_TYPES).map((r) => r.sha);
    const records = port.exec(`SELECT COUNT(*) AS n FROM records WHERE type IN (${marks})`, ...T2_TYPES)[0].n;
    port.exec(`DELETE FROM records WHERE type IN (${marks})`, ...T2_TYPES);
    if(records){const revisions=JSON.parse(meta(port,"web-revisions")??"{}"),revision=newEpoch();for(const type of T2_TYPES)revisions[type]=revision;setMeta(port,"web-revisions",JSON.stringify(revisions));}
    const head = meta(port, "head") ?? "0";
    const cached = cachedCounts(port, head);
    if (cached) {
      let changed = false;
      for (const type of T2_TYPES) {
        if (own(cached, type)) { delete cached[type]; changed = true; }
      }
      if (changed) setMeta(port, "counts", JSON.stringify({ head, counts: cached }));
    }
    port.exec(`DELETE FROM history WHERE type IN (${marks})`, ...T2_TYPES);
    port.exec(`DELETE FROM blob_refs WHERE type IN (${marks})`, ...T2_TYPES);
    const blobs = candidates.filter((sha) => !port.exec("SELECT 1 AS x FROM blob_refs WHERE sha = ? LIMIT 1", sha).length
      && port.exec("SELECT 1 AS x FROM blobs WHERE sha = ?", sha).length);
    for (const sha of blobs) {
      port.exec("DELETE FROM blobs WHERE sha = ?", sha);
      port.exec("INSERT INTO trash (sha) VALUES (?) ON CONFLICT (sha) DO NOTHING", sha);
    }
    return { records: Number(records), blobs };
  });
}

export function read(port, type, id) {
  ready(port);
  if (CATALOG.get(type)?.tier !== "T1") throw new Error("not a T1 type");
  const row = parseRecord(port.exec("SELECT fields, clocks, deleted FROM records WHERE type = ? AND id = ?", type, id)[0]);
  return row && visible(row) ? row.fields : null;
}

export function list(port, type) {
  ready(port);
  if (CATALOG.get(type)?.tier !== "T1") throw new Error("not a T1 type");
  return port.exec("SELECT id, fields, clocks, deleted FROM records WHERE type = ? ORDER BY id", type)
    .map((r) => ({ id: r.id, ...parseRecord(r) })).filter(visible).map((r) => ({ id: r.id, fields: r.fields }));
}

export function counts(port) {
  ready(port);
  const head = meta(port, "head") ?? "0";
  const cached = cachedCounts(port, head);
  if (cached) return cached;
  const out = {};
  for (const r of port.exec("SELECT type, clocks, deleted FROM records")) {
    const deleted = r.deleted ?? null;
    if (deleted === null || visible({ clocks: JSON.parse(r.clocks), deleted })) out[r.type] = (out[r.type] ?? 0) + 1;
  }
  setMeta(port, "counts", JSON.stringify({ head, counts: out }));
  return out;
}

const DAY = 24 * 60 * 60 * 1000;
export const UNNAMED_GRACE = 7 * DAY;
const UNNAMED = "NOT EXISTS (SELECT 1 FROM blob_refs r WHERE r.sha = b.sha)";

function namedByRecords(port) {
  const named = new Map();
  const types = [...CATALOG.values()].filter((e) => e.blobs).map((e) => e.type);
  if (!types.length) return named;
  for (const r of port.exec(`SELECT type, id, fields, seq FROM records WHERE type IN (${types.map(() => "?").join(", ")})`, ...types)) {
    for (const sha of refsIn(JSON.parse(r.fields), new Set())) if (!named.has(sha)) named.set(sha, { type: r.type, id: r.id, seq: Number(r.seq) });
  }
  return named;
}

export function collectUnnamed(port, now, limit = 200) {
  ready(port);
  return port.transaction(() => {
    if (meta(port, "wiping") !== null) return { trashed: 0, next: null };
    if (!advanceBudget(port)) return { trashed: 0, next: now };
    if (meta(port, "space") === null) return { trashed: 0, next: null };
    for (const {sha, lease} of port.exec("SELECT sha,lease FROM blob_uploads WHERE expires<=? ORDER BY expires LIMIT ?", now, limit)) abandonBlob(port, sha, lease);
    const nextUpload = port.exec("SELECT min(expires) at FROM blob_uploads")[0].at;
    let due = port.exec(`SELECT sha FROM blobs b WHERE at <= ? AND ${UNNAMED} ORDER BY at, sha LIMIT ?`, now - UNNAMED_GRACE, limit);
    if (due.length && meta(port, "blob-refs-backfilled") !== "1") {
      const [type, id] = JSON.parse(meta(port, "blob-refs-cursor") ?? '["",""]');
      const types = [...CATALOG.values()].filter(entry => entry.blobs).map(entry => entry.type);
      const rows = port.exec(`SELECT type,id,fields,seq FROM records WHERE type IN (${types.map(() => "?").join(",")})
        AND (type,id)>(?,?) ORDER BY type,id LIMIT ?`, ...types, type, id, 128);
      for (const row of rows) for (const sha of refsIn(JSON.parse(row.fields), new Set())) {
        port.exec(`INSERT INTO blob_refs(sha,type,id,seq) SELECT ?,?,?,? WHERE NOT EXISTS
          (SELECT 1 FROM blob_refs WHERE sha=? AND type=? AND id=?)`, sha,row.type,row.id,row.seq,sha,row.type,row.id);
      }
      if (rows.length === 128) {
        const last = rows.at(-1);
        setMeta(port, "blob-refs-cursor", JSON.stringify([last.type,last.id]));
        return { trashed: 0, next: now };
      }
      setMeta(port, "blob-refs-backfilled", "1");
      due = due.filter(({sha}) => !port.exec("SELECT 1 FROM blob_refs WHERE sha=? LIMIT 1", sha).length);
    }
    for (const {sha} of due) {
      port.exec("DELETE FROM blobs WHERE sha = ?", sha);
      port.exec("INSERT OR IGNORE INTO trash (sha) VALUES (?)", sha);
    }
    const oldest = port.exec(`SELECT at FROM blobs b WHERE ${UNNAMED} ORDER BY at,sha LIMIT 1`)[0]?.at;
    const times = [nextUpload, oldest == null ? null : Number(oldest) + UNNAMED_GRACE].filter(at => at != null);
    return { trashed: due.length, next: times.length ? Math.max(now, Math.min(...times)) : null };
  });
}

export function unnamedDue(port, now) {
  ready(port);
  const looked = Number(meta(port, "unnamed-looked") ?? 0);
  if (now - looked < DAY) return null;
  setMeta(port, "unnamed-looked", String(now));
  const oldest = port.exec(`SELECT MIN(at) AS at FROM blobs b WHERE ${UNNAMED}`)[0]?.at;
  return oldest == null ? null : Math.max(Number(oldest) + UNNAMED_GRACE, now);
}

export function usage(port) {
  ready(port);
  const n = (v) => Number(v ?? 0);
  const blobs = {};
  for (const r of port.exec("SELECT type, COUNT(*) AS count, SUM(size) AS bytes, MAX(size) AS largest FROM blobs GROUP BY type")) {
    const median = port.exec("SELECT size FROM blobs WHERE type = ? ORDER BY size LIMIT 1 OFFSET ?", r.type, Math.floor(n(r.count) / 2))[0]?.size;
    blobs[r.type] = { count: n(r.count), bytes: n(r.bytes), median: n(median), largest: n(r.largest), months: {} };
  }
  for (const r of port.exec("SELECT type, strftime('%Y-%m', at / 1000, 'unixepoch') AS month, COUNT(*) AS count, SUM(size) AS bytes FROM blobs GROUP BY type, month")) {
    blobs[r.type].months[r.month] = { count: n(r.count), bytes: n(r.bytes) };
  }
  const named = namedByRecords(port);
  let unnamed = { count: 0, bytes: 0 };
  for (const r of port.exec(`SELECT sha, size FROM blobs b WHERE ${UNNAMED}`)) if (!named.has(r.sha)) unnamed = { count: unnamed.count + 1, bytes: unnamed.bytes + n(r.size) };
  const records = {};
  for (const r of port.exec("SELECT type, COUNT(*) AS count, SUM(LENGTH(fields) + LENGTH(clocks)) AS chars FROM records GROUP BY type")) records[r.type] = { count: n(r.count), chars: n(r.chars) };
  const history = {};
  for (const r of port.exec("SELECT type, COUNT(*) AS count, SUM(LENGTH(after) + COALESCE(LENGTH(before), 0)) AS chars FROM history GROUP BY type")) history[r.type] = { count: n(r.count), chars: n(r.chars) };
  return { blobs, unnamed, records, history, snapshots: snapshotUsage(port),
    trash: { waiting: n(port.exec("SELECT COUNT(*) AS c FROM trash")[0]?.c), moved: n(port.exec("SELECT COUNT(*) AS c FROM trashed")[0]?.c) } };
}

export function webStatus(port, types) {
  ready(port);
  const revisions=JSON.parse(meta(port,"web-revisions")??"{}");
  return {epoch:epochOf(port),consents:consentsOf(port),
    revisions:Object.fromEntries([...new Set(types)].sort().map(type=>[type,revisions[type]??0]))};
}

function parseEpochParam(raw) {
  if (raw === undefined || raw === null) return { value: null };
  if (typeof raw === "number") return Number.isFinite(raw) ? { value: raw } : { error: "bad_request" };
  if (typeof raw !== "string" || !/^-?\d+(?:\.\d+)?$/.test(raw)) return { error: "bad_request" };
  const value = Number(raw);
  return Number.isFinite(value) ? { value } : { error: "bad_request" };
}

function parseDayParam(raw) {
  if (raw === undefined || raw === null) return { value: null };
  if (typeof raw !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(raw)) return { error: "bad_request" };
  const [y, m, d] = raw.split("-").map(Number);
  const dt = new Date(Date.UTC(y, m - 1, d));
  if (dt.getUTCFullYear() !== y || dt.getUTCMonth() + 1 !== m || dt.getUTCDate() !== d) return { error: "bad_request" };
  return { value: raw };
}

export function parseRecordWindow(type, query = {}) {
  const from = parseEpochParam(query.from), to = parseEpochParam(query.to);
  const fromDay = parseDayParam(query.fromDay), toDay = parseDayParam(query.toDay);
  if (from.error || to.error || fromDay.error || toDay.error) return { error: "bad_request" };
  const hasTime = from.value !== null || to.value !== null;
  const hasDay = fromDay.value !== null || toDay.value !== null;
  if (!hasTime && !hasDay) return { window: null };
  if (from.value !== null && to.value !== null && from.value >= to.value) return { error: "bad_request" };
  if (fromDay.value !== null && toDay.value !== null && fromDay.value > toDay.value) return { error: "bad_request" };
  if (hasTime && !WEB_DATED_LIST.includes(type) && type !== "food.dose") return { error: "bad_request" };
  if (hasDay && type !== "plan.override" && type !== "food.dose") return { error: "bad_request" };
  return { window: { from: from.value, to: to.value, fromDay: fromDay.value, toDay: toDay.value } };
}

function browseWindowed(port, type, after, limit, ordered, window) {
  const formatRow = r => ordered
    ? { id: r.id, fields: JSON.parse(r.fields), cursor: JSON.stringify([r.sort, r.id]) }
    : { id: r.id, fields: JSON.parse(r.fields) };
  if (WEB_DATED_LIST.includes(type)) {
    const clauses = [`type = ?`, `type IN ${WEB_DATED_TYPES}`, WEB_DATE_HAS_NUMBER, VISIBLE_SQL];
    const args = [type];
    if (window.from !== null) { clauses.push(`(${WEB_DATE}) >= ?`); args.push(window.from); }
    if (window.to !== null) { clauses.push(`(${WEB_DATE}) < ?`); args.push(window.to); }
    if (after) {
      let marker;
      try { marker = JSON.parse(after); } catch {}
      if (!Array.isArray(marker) || marker.length !== 2 || !Number.isFinite(marker[0]) || typeof marker[1] !== "string")
        return { records: [], next: null };
      clauses.push(`((${WEB_DATE}) < ? OR ((${WEB_DATE}) = ? AND id > ?))`);
      args.push(marker[0], marker[0], marker[1]);
    }
    const rows = port.exec(`SELECT id, fields, (${WEB_DATE}) AS sort FROM records WHERE ${clauses.join(" AND ")} ORDER BY (${WEB_DATE}) DESC, id LIMIT ?`, ...args, limit + 1);
    const page = rows.slice(0, limit);
    return {
      records: page.map(formatRow),
      next: rows.length > limit ? JSON.stringify([page.at(-1).sort, page.at(-1).id]) : null,
    };
  }
  if (type === "plan.override") {
    const clauses = [`type = 'plan.override'`, VISIBLE_SQL];
    const args = [];
    if (window.fromDay !== null) { clauses.push(`(${WEB_OVERRIDE_DAY}) >= ?`); args.push(window.fromDay); }
    if (window.toDay !== null) { clauses.push(`(${WEB_OVERRIDE_DAY}) <= ?`); args.push(window.toDay); }
    if (after) {
      let marker;
      try { marker = JSON.parse(after); } catch {}
      if (!Array.isArray(marker) || marker.length !== 2 || typeof marker[0] !== "string" || typeof marker[1] !== "string")
        return { records: [], next: null };
      clauses.push(`((${WEB_OVERRIDE_DAY}) > ? OR ((${WEB_OVERRIDE_DAY}) = ? AND id > ?))`);
      args.push(marker[0], marker[0], marker[1]);
    }
    const rows = port.exec(`SELECT id, fields, (${WEB_OVERRIDE_DAY}) AS sort FROM records WHERE ${clauses.join(" AND ")} ORDER BY (${WEB_OVERRIDE_DAY}) ASC, id ASC LIMIT ?`, ...args, limit + 1);
    const page = rows.slice(0, limit);
    return {
      records: page.map(r => ({ id: r.id, fields: JSON.parse(r.fields) })),
      next: rows.length > limit ? JSON.stringify([page.at(-1).sort, page.at(-1).id]) : null,
    };
  }
  if (type === "food.dose") {
    const hasDay = window.fromDay !== null || window.toDay !== null;
    const hasTime = window.from !== null || window.to !== null;
    let phase = hasDay ? "d" : "t", marker = null;
    if (after) {
      try { marker = JSON.parse(after); } catch {}
      const validDay = Array.isArray(marker) && marker[0] === "d" && marker.length === 3 && typeof marker[1] === "string" && typeof marker[2] === "string";
      const validTimeStart = Array.isArray(marker) && marker[0] === "t" && marker.length === 1;
      const validTime = Array.isArray(marker) && marker[0] === "t" && marker.length === 3 && Number.isFinite(marker[1]) && typeof marker[2] === "string";
      if (!validDay && !validTimeStart && !validTime) return { records: [], next: null };
      phase = marker[0];
    }
    const queryDay = (take, cursor) => {
      const clauses = [`type = 'food.dose'`, `(${WEB_DOSE_DAY}) IS NOT NULL`, VISIBLE_SQL];
      const args = [];
      if (window.fromDay !== null) { clauses.push(`(${WEB_DOSE_DAY}) >= ?`); args.push(window.fromDay); }
      if (window.toDay !== null) { clauses.push(`(${WEB_DOSE_DAY}) <= ?`); args.push(window.toDay); }
      if (cursor) {
        clauses.push(`((${WEB_DOSE_DAY}) > ? OR ((${WEB_DOSE_DAY}) = ? AND id > ?))`);
        args.push(cursor[1], cursor[1], cursor[2]);
      }
      return port.exec(`SELECT id, fields, (${WEB_DOSE_DAY}) AS sort FROM records WHERE ${clauses.join(" AND ")} ORDER BY (${WEB_DOSE_DAY}) ASC, id ASC LIMIT ?`, ...args, take);
    };
    const queryTime = (take, cursor) => {
      const dateExpr = webNumber("date");
      const clauses = [`type = 'food.dose'`, `(${WEB_DOSE_DAY}) IS NULL`, DOSE_DATE_HAS_NUMBER, VISIBLE_SQL];
      const args = [];
      if (window.from !== null) { clauses.push(`(${dateExpr}) >= ?`); args.push(window.from); }
      if (window.to !== null) { clauses.push(`(${dateExpr}) < ?`); args.push(window.to); }
      if (cursor && cursor.length === 3) {
        clauses.push(`((${dateExpr}) < ? OR ((${dateExpr}) = ? AND id > ?))`);
        args.push(cursor[1], cursor[1], cursor[2]);
      }
      return port.exec(`SELECT id, fields, (${dateExpr}) AS sort FROM records WHERE ${clauses.join(" AND ")} ORDER BY (${dateExpr}) DESC, id ASC LIMIT ?`, ...args, take);
    };
    const out = [];
    if (phase === "d" && hasDay) {
      const rows = queryDay(limit + 1, marker);
      if (rows.length > limit) {
        const page = rows.slice(0, limit);
        return {
          records: page.map(r => ({ id: r.id, fields: JSON.parse(r.fields) })),
          next: JSON.stringify(["d", page.at(-1).sort, page.at(-1).id]),
        };
      }
      out.push(...rows.map(r => ({ id: r.id, fields: JSON.parse(r.fields) })));
      if (!hasTime) return { records: out, next: null };
      const remaining = limit - out.length;
      const fallback = queryTime(remaining + 1, null);
      const page = fallback.slice(0, remaining);
      out.push(...page.map(r => ({ id: r.id, fields: JSON.parse(r.fields) })));
      const next = fallback.length > remaining
        ? (page.length ? JSON.stringify(["t", page.at(-1).sort, page.at(-1).id]) : JSON.stringify(["t"]))
        : null;
      return { records: out, next };
    }
    if (phase === "t" && hasTime) {
      const rows = queryTime(limit + 1, marker);
      const page = rows.slice(0, limit);
      return {
        records: page.map(r => ({ id: r.id, fields: JSON.parse(r.fields) })),
        next: rows.length > limit ? JSON.stringify(["t", page.at(-1).sort, page.at(-1).id]) : null,
      };
    }
    return { records: [], next: null };
  }
  return { records: [], next: null };
}

export function browse(port, type, after = "", limit = 100, ordered = false, window = null) {
  ready(port);
  const entry = CATALOG.get(type);
  if (!entry || (entry.tier === "T2" && !consentsOf(port).health)) return { records: [], next: null };
  if (window && (window.from != null || window.to != null || window.fromDay != null || window.toDay != null)) {
    return browseWindowed(port, type, after, limit, ordered, {
      from: window.from ?? null,
      to: window.to ?? null,
      fromDay: window.fromDay ?? null,
      toDay: window.toDay ?? null,
    });
  }
  if (ordered) {
    const routine = type === 'plan.routine';
    if (!routine && !WEB_DATED_LIST.includes(type)) return { records: [], next: null };
    const sort = routine ? `(${webNumber('hour')} * 60 + ${webNumber('minute')})` : `(${WEB_DATE})`;
    const direction = routine ? 'ASC' : 'DESC';
    const where = routine
      ? "AND COALESCE(json_type(fields,'$.v.enabled'),json_type(fields,'$.enabled'),'true') <> 'false'"
      : `AND type IN ${WEB_DATED_TYPES}`;
    let boundary = '', args = [];
    if (after) {
      let marker;
      try { marker = JSON.parse(after); } catch {}
      if (!Array.isArray(marker) || marker.length !== 2 || !Number.isFinite(marker[0]) || typeof marker[1] !== 'string')
        return { records: [], next: null };
      boundary = `AND (${sort} ${routine ? '>' : '<'} ? OR (${sort} = ? AND id > ?))`;
      args = [marker[0], marker[0], marker[1]];
    }
    const rows = port.exec(`SELECT id, fields, ${sort} AS sort FROM records WHERE type = ? ${where}
      AND ${VISIBLE_SQL}
      ${boundary} ORDER BY ${sort} ${direction}, id LIMIT ?`, type, ...args, limit + 1);
    const page = rows.slice(0, limit);
    return { records: page.map(r => ({ id:r.id, fields:JSON.parse(r.fields), cursor:JSON.stringify([r.sort, r.id]) })),
      next: rows.length > limit ? JSON.stringify([page.at(-1).sort, page.at(-1).id]) : null };
  }
  const rows = port.exec("SELECT id, fields, clocks, deleted FROM records WHERE type = ? AND id > ? ORDER BY id LIMIT ?",
    type, after, limit + 1);
  const page = rows.slice(0, limit);
  return {
    records: page.map((r) => ({ id: r.id, ...parseRecord(r) })).filter(visible).map((r) => ({ id: r.id, fields: r.fields })),
    next: rows.length > limit ? page.at(-1).id : null,
  };
}

export function webBlob(port, type, id, field) {
  ready(port);
  const entry = CATALOG.get(type);
  if (!entry?.blobs?.[field] || (entry.tier === "T2" && !consentsOf(port).health)) return null;
  const record = parseRecord(port.exec("SELECT fields, clocks, deleted FROM records WHERE type = ? AND id = ?", type, id)[0]);
  const ref = record?.fields[field];
  return record && visible(record) && isBlobRef(ref) && SHA.test(ref.$blob) ? ref : null;
}

export function wipe(port, { space, now }) {
  ready(port);
  port.transaction(() => {
    for (const table of ["records", "snapshot_usage", "history", "blob_uploads", "blobs", "blob_refs", "consent", "trash", "trashed", "recycled_files", "meta"]) port.exec(`DELETE FROM ${table}`);
    setMeta(port, "space", space);
    setMeta(port, "wiping", String(now));
    setMeta(port, "epoch", newEpoch());
  });
}

export function trashList(port, limit) {
  ready(port);
  const wiping = meta(port, "wiping");
  return {
    space: meta(port, "space"),
    wiping: wiping === null ? null : Number(wiping),
    shas: port.exec("SELECT sha FROM trash ORDER BY sha LIMIT ?", limit).map((r) => r.sha),
  };
}
export function trashPending(port) {
  ready(port);
  return meta(port, "wiping") !== null || port.exec("SELECT 1 AS x FROM trash LIMIT 1").length > 0;
}
export function takeTrash(port, sha, now = Date.now()) {
  return port.transaction(() => {
    if (!port.exec("SELECT 1 AS x FROM trash WHERE sha = ?", sha).length) return false;
    port.exec("DELETE FROM trash WHERE sha = ?", sha);
    port.exec("INSERT INTO trashed (sha) VALUES (?) ON CONFLICT (sha) DO NOTHING", sha);
    port.exec("UPDATE recycled_files SET expires=? WHERE sha=?",now+30*DAY,sha);
    return true;
  });
}
export function untakeTrash(port, sha) {
  port.transaction(() => {
    if (!port.exec("SELECT 1 AS x FROM trashed WHERE sha = ?", sha).length) return;
    port.exec("DELETE FROM trashed WHERE sha = ?", sha);
    port.exec("INSERT INTO trash (sha) VALUES (?) ON CONFLICT (sha) DO NOTHING", sha);
  });
}
export function expireRecycled(port,now,limit) {
  ready(port);
  return port.transaction(() => {
    const due = port.exec("SELECT sha FROM recycled_files WHERE expires<=? ORDER BY expires,sha LIMIT ?",now,limit);
    for (const {sha} of due) {
      port.exec("DELETE FROM trashed WHERE sha=?",sha);
      port.exec("DELETE FROM recycled_files WHERE sha=?",sha);
    }
    return port.exec("SELECT min(expires) next FROM recycled_files WHERE expires IS NOT NULL")[0].next;
  });
}

export const stillTrashed = (port, sha) => port.exec("SELECT 1 AS x FROM trashed WHERE sha = ?", sha).length > 0;

export function* exportRows(port, chunk = 200) {
  ready(port);
  for (let after = 0; ;) {
    const rows = port.exec("SELECT type, id, fields, clocks, deleted, seq FROM records WHERE seq > ? ORDER BY seq LIMIT ?", after, chunk);
    for (const r of rows) yield { kind: "record", type: r.type, id: r.id, ...parseRecord(r), seq: Number(r.seq) };
    if (rows.length < chunk) break;
    after = Number(rows.at(-1).seq);
  }
  for (let after = 0; ;) {
    const rows = port.exec("SELECT seq, type, id, device, at, before, after FROM history WHERE seq > ? ORDER BY seq LIMIT ?", after, chunk);
    for (const h of rows) {
      yield { kind: "history", seq: Number(h.seq), type: h.type, id: h.id, device: h.device, at: Number(h.at),
              before: h.before ? JSON.parse(h.before) : null, after: JSON.parse(h.after) };
    }
    if (rows.length < chunk) break;
    after = Number(rows.at(-1).seq);
  }
  for (let after = ""; ;) {
    const rows = port.exec("SELECT sha, size, at, type FROM blobs WHERE sha > ? ORDER BY sha LIMIT ?", after, chunk);
    for (const b of rows) yield { kind: "blob", sha: b.sha, size: Number(b.size), at: Number(b.at), type: b.type };
    if (rows.length < chunk) break;
    after = rows.at(-1).sha;
  }
  for (const c of port.exec("SELECT kind, version, at, device FROM consent ORDER BY kind")) {
    yield { kind: "consent", consent: c.kind, version: c.version, at: Number(c.at), device: c.device ?? null };
  }
}

export function exportResponse(port) {
  const rows = exportRows(port);
  const stream = new ReadableStream({
    pull(controller) {
      let text = "";
      for (let i = 0; i < 100; i++) {
        const next = rows.next();
        if (next.done) { if (text) controller.enqueue(encoder.encode(text)); controller.close(); return; }
        text += JSON.stringify(next.value) + "\n";
      }
      controller.enqueue(encoder.encode(text));
    },
  });
  return new Response(stream, { headers: { "content-type": "application/x-ndjson" } });
}

export function setCalendarPreference(port, { calendarID, preference, enabled, now }) {
  ready(port);
  if (typeof calendarID !== "string" || !calendarID || calendarID.length > 1024
    || !["included", "notifications"].includes(preference) || typeof enabled !== "boolean") return { error: "bad_request" };
  return port.transaction(() => {
    const type = "core.smartSettings", id = "smart-settings";
    const before = parseRecord(port.exec("SELECT fields, clocks, deleted FROM records WHERE type = ? AND id = ?", type, id)[0]);
    if (!before || !visible(before) || !before.fields.v?.settings
      || (preference === "included" && before.fields.v.calendarIDsAreGoogle !== true)) return { error: "not_ready" };
    const fields = structuredClone(before.fields), snapshot = fields.v;
    const key = preference === "included" ? "excludedCalendarIDs" : "mutedCalendarIDs";
    const value = preference === "included" ? calendarInfoID(calendarID) : calendarID;
    const values = new Set(snapshot.settings[key] ?? []);
    if (enabled) values.delete(value); else values.add(value);
    snapshot.settings[key] = [...values].sort();
    if(canonical(snapshot.settings)===canonical(before.fields.v.settings))return {settings:snapshot.settings,updatedAt:snapshot.updatedAt};
    snapshot.updatedAt = Math.max(now / 1000 - 978307200, Number(snapshot.updatedAt ?? 0) + 0.001);
    const latest = [meta(port, "hlc") ?? "", ...Object.values(before.clocks)].sort().at(-1);
    let wall = Math.max(now, Number(latest?.slice(0, 13) || 0));
    let counter = wall === Number(latest?.slice(0, 13)) ? parseInt(latest.slice(14, 18), 16) + 1 : 0;
    if (counter > 65535) { wall++; counter = 0; }
    const clock = `${String(wall).padStart(13, "0")}.${counter.toString(16).padStart(4, "0")}.web`;
    if (bytes(canonical(fields)) > MOST_FIELD_BYTES) return { error: "too_large" };
    const clocks = { ...before.clocks, v: clock }, startHead = Number(meta(port, "head") ?? 0), head = startHead + 1;
    const after = { fields, clocks, deleted: before.deleted };
    port.exec("UPDATE records SET fields = ?, clocks = ?, seq = ? WHERE type = ? AND id = ?", canonical(fields), canonical(clocks), head, type, id);
    port.exec("INSERT INTO history (seq, type, id, device, at, before, after) VALUES (?, ?, ?, ?, ?, ?, ?)",
      head, type, id, "web", now, canonical(before), canonical(after));
    setMeta(port, "head", head); setMeta(port, "hlc", clock);
    const cached = cachedCounts(port, startHead);
    if (cached) setMeta(port, "counts", JSON.stringify({ head: String(head), counts: cached }));
    const revisions=JSON.parse(meta(port,"web-revisions")??"{}");revisions[type]=head;setMeta(port,"web-revisions",JSON.stringify(revisions));
    return { settings: snapshot.settings, updatedAt: snapshot.updatedAt };
  });
}
