import { snoozeState, SNOOZED_PREFIX, RETURNED } from "./mail-snooze.js";
import { effectiveMessageDate } from "./mail-date.js";

const DAY = 24 * 60 * 60 * 1000;
export const RETAIN_GONE = 30 * DAY;
export const FEED_MAX = 1000;
const SYSTEM_FIRST = ["INBOX", "UNREAD", "STARRED", "DRAFT", "SENT", "IMPORTANT"];
const SYSTEM_LAST = ["TRASH", "SPAM"];

const SCHEMA = [
  "CREATE TABLE IF NOT EXISTS sender_policy(sender TEXT PRIMARY KEY,blocked INTEGER NOT NULL,revision INTEGER NOT NULL,operation TEXT NOT NULL,blocked_since INTEGER NOT NULL)",
  "CREATE INDEX IF NOT EXISTS sender_policy_blocked ON sender_policy(blocked)",
  "CREATE TABLE IF NOT EXISTS sender_policy_applied(id TEXT PRIMARY KEY,period INTEGER NOT NULL)",
  "CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)",
  `CREATE TABLE IF NOT EXISTS msg (id TEXT PRIMARY KEY, thread TEXT NOT NULL, hist INTEGER NOT NULL DEFAULT 0,
     labels TEXT, known INTEGER NOT NULL DEFAULT 0, date INTEGER, seq INTEGER NOT NULL DEFAULT 0,
     gone INTEGER NOT NULL DEFAULT 0, gone_at INTEGER, cached INTEGER NOT NULL DEFAULT 0, used_at INTEGER,
     first_gen INTEGER NOT NULL DEFAULT 0)`,
  "CREATE INDEX IF NOT EXISTS msg_seq ON msg (seq) WHERE seq > 0",
  `CREATE INDEX IF NOT EXISTS msg_inbox ON msg (date DESC) WHERE seq > 0 AND gone = 0 AND instr(labels, '"INBOX"') > 0`,
  "CREATE INDEX IF NOT EXISTS msg_gone ON msg (gone_at) WHERE gone = 1",
  "CREATE INDEX IF NOT EXISTS msg_cached ON msg (used_at) WHERE cached > 0",
  "CREATE INDEX IF NOT EXISTS msg_fill ON msg (length(id), id) WHERE cached = 0 AND gone = 0",
  "CREATE TABLE IF NOT EXISTS mark (label TEXT NOT NULL, id TEXT NOT NULL, PRIMARY KEY (label, id)) WITHOUT ROWID",
  "CREATE TABLE IF NOT EXISTS verify (id TEXT PRIMARY KEY, prio INTEGER NOT NULL, reason TEXT NOT NULL, at INTEGER NOT NULL) WITHOUT ROWID",
  "CREATE TABLE IF NOT EXISTS fetch (id TEXT PRIMARY KEY, prio INTEGER NOT NULL, at INTEGER NOT NULL) WITHOUT ROWID",
  "CREATE INDEX IF NOT EXISTS msg_thread ON msg (thread)",
  "CREATE TABLE IF NOT EXISTS label (id TEXT PRIMARY KEY, name TEXT NOT NULL) WITHOUT ROWID",
  `CREATE TABLE IF NOT EXISTS snooze (thread TEXT PRIMARY KEY, due INTEGER, tries INTEGER NOT NULL DEFAULT 0,
     retry_at INTEGER, rule TEXT) WITHOUT ROWID`,
  "CREATE INDEX IF NOT EXISTS snooze_due ON snooze (due) WHERE due IS NOT NULL",
  "CREATE TABLE IF NOT EXISTS snooze_dirty (thread TEXT PRIMARY KEY) WITHOUT ROWID",
  "CREATE TABLE IF NOT EXISTS text_todo (id TEXT PRIMARY KEY, parts TEXT, tries INTEGER NOT NULL DEFAULT 0) WITHOUT ROWID",
  "CREATE INDEX IF NOT EXISTS text_todo_order ON text_todo (length(id), id)",
  "CREATE TABLE IF NOT EXISTS text (id TEXT PRIMARY KEY, state INTEGER NOT NULL, bytes INTEGER NOT NULL DEFAULT 0) WITHOUT ROWID",
  "CREATE TABLE IF NOT EXISTS sender_seen (hash TEXT PRIMARY KEY, at INTEGER NOT NULL) WITHOUT ROWID",
];

export function migrate(port) {
  for (const sql of SCHEMA) port.exec(sql);
  if (getMeta(port, "text_backfilled") === null) {
    port.exec("INSERT OR IGNORE INTO text_todo (id, parts) SELECT id, NULL FROM msg WHERE cached > 0 AND gone = 0");
    setMeta(port, "text_backfilled", 1);
  }
  if (getMeta(port, "text_requeued") === null) {
    port.exec("INSERT OR IGNORE INTO text_todo (id, parts) SELECT id, NULL FROM text WHERE state IN (2, 3)");
    port.exec("DELETE FROM text WHERE state IN (2, 3)");
    port.exec("INSERT OR IGNORE INTO text_todo (id, parts) SELECT id, NULL FROM msg WHERE cached > 0 AND gone = 0 AND id NOT IN (SELECT id FROM text)");
    setMeta(port, "text_requeued", 1);
  }
  if (getMeta(port, "text_requeued_media") === null) {
    port.exec("INSERT OR IGNORE INTO text_todo (id, parts) SELECT id, NULL FROM text WHERE state IN (2, 3)");
    port.exec("DELETE FROM text WHERE state IN (2, 3)");
    port.exec("UPDATE text_todo SET tries = 0");
    setMeta(port, "text_requeued_media", 1);
  }
}

export function noteSender(port, hash, now) {
  port.exec("INSERT INTO sender_seen (hash, at) VALUES (?, ?) ON CONFLICT (hash) DO UPDATE SET at = MAX(sender_seen.at, excluded.at)", hash, now);
}
export function seenSenders(port, hashes) {
  const out = [];
  for (let i = 0; i < hashes.length; i += 90) {
    const part = hashes.slice(i, i + 90);
    out.push(...port.exec(`SELECT hash FROM sender_seen WHERE hash IN (${part.map(() => "?").join(",")})`, ...part).map((r) => r.hash));
  }
  return out;
}
export function senderBackfillNext(port, { after, limit }) {
  return port.exec("SELECT rowid AS r, id FROM msg WHERE rowid > ? AND cached > 0 AND gone = 0 ORDER BY rowid LIMIT ?", after, limit);
}

export function getMeta(port, key) { return port.exec("SELECT value FROM meta WHERE key = ?", key)[0]?.value ?? null; }
export function setMeta(port, key, value) {
  if (value === null || value === undefined) port.exec("DELETE FROM meta WHERE key = ?", key);
  else port.exec("INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value", key, String(value));
}
const num = (value) => (value === null || value === undefined || value === "" ? null : Number(value));
const labelsOf = (row) => (row?.labels ? JSON.parse(row.labels) : []);
const json = (labels) => JSON.stringify([...new Set(labels)].sort());
const row = (port, id) => port.exec("SELECT * FROM msg WHERE id = ?", id)[0] ?? null;
const validID = (id) => typeof id === "string" && id.length > 0 && id.length <= 256 && !/[\x00-\x1f]/.test(id);

function nextSeq(port) {
  const n = Number(getMeta(port, "seq") ?? 0) + 1;
  setMeta(port, "seq", n);
  return n;
}
function publish(port, id) { port.exec("UPDATE msg SET seq = ? WHERE id = ?", nextSeq(port), id); }
export function generation(port) { return Number(getMeta(port, "gen") ?? 0); }
export function checkpoint(port) { return num(getMeta(port, "checkpoint")); }
export function scanState(port) { const s = getMeta(port, "scan"); return s ? JSON.parse(s) : null; }
export function complete(port) { return getMeta(port, "complete") !== null; }

export function ensure(port, { sub, email, account, epoch, now }) {
  migrate(port);
  return port.transaction(() => {
    const existing = getMeta(port, "sub");
    if (existing && existing !== sub) throw new Error("mailbox belongs to another identity");
    if (!existing) {
      setMeta(port, "sub", sub);
      setMeta(port, "epoch", epoch);
      setMeta(port, "created_at", now);
    }
    setMeta(port, "email", email.toLowerCase());
    setMeta(port, "account", account);
    return identity(port);
  });
}
export function identity(port) {
  return { sub: getMeta(port, "sub"), email: getMeta(port, "email"), account: getMeta(port, "account"), epoch: getMeta(port, "epoch") };
}

export function scanOrder(labels) {
  const ids = new Set(labels);
  const first = SYSTEM_FIRST.filter((l) => ids.has(l));
  const categories = [...ids].filter((l) => l.startsWith("CATEGORY_")).sort();
  const last = SYSTEM_LAST.filter((l) => ids.has(l));
  const rest = [...ids].filter((l) => !first.includes(l) && !last.includes(l) && !categories.includes(l)).sort();
  return [...first, ...categories, ...rest, ...last, ...["INBOX", "UNREAD"].filter((l) => ids.has(l)), ""];
}

export function begin(port, { historyId, labels, now }) {
  return port.transaction(() => {
    setMeta(port, "checkpoint", historyId);
    setMeta(port, "polled_at", now);
    setMeta(port, "labels", JSON.stringify(labels));
    const gen = generation(port) + 1;
    setMeta(port, "gen", gen);
    port.exec("DELETE FROM mark");
    const scan = { gen, floor: historyId, order: scanOrder(labels), index: 0, token: null, phase: "listing", after: 0, head: gen === 1 };
    setMeta(port, "scan", JSON.stringify(scan));
    return scan;
  });
}

export function expire(port) {
  port.transaction(() => { setMeta(port, "checkpoint", null); setMeta(port, "scan", null); port.exec("DELETE FROM mark"); });
}

function queueVerify(port, id, reason, now, prio = 1) {
  port.exec(`INSERT INTO verify (id, prio, reason, at) VALUES (?, ?, ?, ?)
    ON CONFLICT (id) DO UPDATE SET prio = MIN(verify.prio, excluded.prio)`, id, prio, reason, now);
}
function queueFetch(port, id, prio, now) {
  port.exec("INSERT INTO fetch (id, prio, at) VALUES (?, ?, ?) ON CONFLICT (id) DO UPDATE SET prio = MIN(fetch.prio, excluded.prio)", id, prio, now);
}
export function verifyNext(port, { limit, prio = null }) {
  return prio === null
    ? port.exec("SELECT id, reason FROM verify ORDER BY prio, at, id LIMIT ?", limit)
    : port.exec("SELECT id, reason FROM verify WHERE prio <= ? ORDER BY prio, at, id LIMIT ?", prio, limit);
}
export function verifyDone(port, id) { port.exec("DELETE FROM verify WHERE id = ?", id); }
export function fetchNext(port, limit) { return port.exec("SELECT id FROM fetch ORDER BY prio, at, id LIMIT ?", limit).map((r) => r.id); }
export function fetchDone(port, id) { port.exec("DELETE FROM fetch WHERE id = ?", id); }
export const FETCH_TRIES = 3;
export function fetchFailed(port, id, at) {
  port.exec("UPDATE fetch SET prio = prio + 10, at = ? WHERE id = ?", at, id);
  port.exec("DELETE FROM fetch WHERE id = ? AND prio >= ?", id, 1 + 10 * FETCH_TRIES);
}
export function isNewMail(port, id) { return port.exec("SELECT 1 AS x FROM fetch WHERE id = ? AND prio = 1", id).length > 0; }

export function applyHistory(port, page, { start, now }) {
  const records = Array.isArray(page?.history) ? page.history : [];
  const end = num(page?.historyId);
  if (end === null || !Number.isFinite(end) || end < start || (page.nextPageToken && !records.length)
      || !records.every((r) => num(r?.id) > start && num(r.id) <= end)) throw new Error("history page invalid");
  return port.transaction(() => {
    if (checkpoint(port) !== start) throw new Error("checkpoint moved");
    const gen = generation(port);
    const dropContent = [];
    let changed = 0;
    for (const record of records) {
      const h = num(record.id);
      for (const added of record.messagesAdded ?? []) {
        const m = added?.message;
        if (!validID(m?.id) || !validID(m.threadId)) continue;
        if (!row(port, m.id)) {
          port.exec("INSERT INTO msg (id, thread, hist, labels, first_gen) VALUES (?, ?, ?, ?, ?)",
            m.id, m.threadId, h, Array.isArray(m.labelIds) ? json(m.labelIds) : null, gen);
          queueFetch(port, m.id, 1, now);
          labelsWritten(port, m.threadId, Array.isArray(m.labelIds) ? m.labelIds : []);
        }
      }
      for (const deleted of record.messagesDeleted ?? []) {
        const m = deleted?.message;
        if (!validID(m?.id)) continue;
        const r = row(port, m.id);
        if (!r) {
          port.exec("INSERT INTO msg (id, thread, hist, gone, gone_at, first_gen) VALUES (?, ?, ?, 1, ?, ?)", m.id, validID(m.threadId) ? m.threadId : "", h, now, gen);
          publish(port, m.id);
        } else if (!r.gone && h > r.hist) {
          port.exec("UPDATE msg SET gone = 1, gone_at = ?, hist = ? WHERE id = ?", now, h, m.id);
          labelsWritten(port, r.thread, labelsOf(r));
          port.exec("DELETE FROM verify WHERE id = ?", m.id);
          port.exec("DELETE FROM fetch WHERE id = ?", m.id);
          if (r.cached) dropContent.push(m.id);
          publish(port, m.id);
          changed++;
        }
      }
      for (const [list, add] of [[record.labelsAdded, true], [record.labelsRemoved, false]]) {
        for (const change of list ?? []) {
          const m = change?.message, ids = change?.labelIds;
          if (!validID(m?.id) || !Array.isArray(ids)) continue;
          const r = row(port, m.id);
          if (!r) {
            if (!validID(m.threadId)) continue;
            port.exec("INSERT INTO msg (id, thread, hist, labels, first_gen) VALUES (?, ?, ?, ?, ?)",
              m.id, m.threadId, h, json(add ? ids.filter(validID) : []), gen);
            queueVerify(port, m.id, "history", now);
            labelsWritten(port, m.threadId, ids);
            continue;
          }
          if (r.gone || h <= r.hist) continue;
          const labels = new Set(labelsOf(r));
          for (const l of ids) if (validID(l)) add ? labels.add(l) : labels.delete(l);
          port.exec("UPDATE msg SET labels = ?, hist = ? WHERE id = ?", json(labels), h, m.id);
          labelsWritten(port, r.thread, ids, labelsOf(r));
          if (r.known) { publish(port, m.id); changed++; }
        }
      }
    }
    const next = page.nextPageToken ? num(records.at(-1).id) : end;
    setMeta(port, "checkpoint", next);
    setMeta(port, "polled_at", now);
    return { checkpoint: next, dropContent, changed };
  });
}

export function applyListing(port, { label, ids, floor, now, mark = true, verifyOnly = false }) {
  return port.transaction(() => {
    const gen = generation(port);
    for (const listed of ids) {
      if (!validID(listed?.id) || !validID(listed.threadId)) continue;
      if (mark) port.exec("INSERT OR IGNORE INTO mark (label, id) VALUES (?, ?)", label, listed.id);
      const r = row(port, listed.id);
      if (!r) {
        port.exec("INSERT INTO msg (id, thread, hist, labels, first_gen) VALUES (?, ?, ?, ?, ?)",
          listed.id, listed.threadId, floor, json(label && !verifyOnly ? [label] : []), gen);
        if (verifyOnly) queueVerify(port, listed.id, "listing", now);
        else if (label) labelsWritten(port, listed.threadId, [label]);
        continue;
      }
      if (r.gone || !label) continue;
      const labels = labelsOf(r);
      if (labels.includes(label)) continue;
      if (r.hist <= floor && !verifyOnly) {
        port.exec("UPDATE msg SET labels = ? WHERE id = ?", json([...labels, label]), listed.id);
        labelsWritten(port, r.thread, labels, [label]);
        if (r.known) publish(port, listed.id);
      } else {
        queueVerify(port, listed.id, "listing", now);
      }
    }
  });
}

export function closeBatch(port, { scan, now, limit = 500 }) {
  return port.transaction(() => {
    const rows = port.exec("SELECT rowid AS r, * FROM msg WHERE rowid > ? AND gone = 0 ORDER BY rowid LIMIT ?", scan.after, limit);
    const marked = (label, id) => port.exec("SELECT 1 AS x FROM mark WHERE label = ? AND id = ?", label, id).length > 0;
    for (const r of rows) {
      const listed = marked("", r.id);
      if (r.first_gen < scan.gen && r.hist <= scan.floor) {
        if (!listed || labelsOf(r).some((l) => !marked(l, r.id))) queueVerify(port, r.id, "close", now);
        continue;
      }
      if (r.known) continue;
      if (listed && r.hist <= scan.floor) {
        port.exec("UPDATE msg SET known = 1, labels = COALESCE(labels, '[]') WHERE id = ?", r.id);
        publish(port, r.id);
      } else if (r.hist > scan.floor && !port.exec("SELECT 1 AS x FROM fetch WHERE id = ?", r.id).length) {
        queueVerify(port, r.id, "close", now);
      }
    }
    if (rows.length === limit) {
      setMeta(port, "scan", JSON.stringify({ ...scan, after: rows.at(-1).r }));
      return false;
    }
    port.exec("DELETE FROM mark");
    setMeta(port, "scan", null);
    setMeta(port, "complete", scan.gen);
    setMeta(port, "fill", null);
    return true;
  });
}

export function applyRead(port, message, { floor, now }) {
  const h = Math.max(num(message?.historyId) ?? 0, floor ?? 0);
  if (!validID(message?.id) || !validID(message.threadId)) throw new Error("message invalid");
  const labels = Array.isArray(message.labelIds) ? message.labelIds.filter(validID) : [];
  const date = effectiveMessageDate(message, { now });
  return port.transaction(() => {
    const r = row(port, message.id);
    if (r?.gone) return { stale: true, gone: true };
    port.exec("DELETE FROM verify WHERE id = ?", message.id);
    if (!r) {
      port.exec("INSERT INTO msg (id, thread, hist, labels, known, date, first_gen) VALUES (?, ?, ?, ?, 1, ?, ?)",
        message.id, message.threadId, h, json(labels), date, generation(port));
      publish(port, message.id);
      labelsWritten(port, message.threadId, labels);
      return { stale: false };
    }
    if (h < r.hist) {
      if (date !== null && (r.date === null || date > r.date)) {
        port.exec("UPDATE msg SET date = ? WHERE id = ?", date, message.id);
        if (r.known) publish(port, message.id);
      }
      return { stale: true };
    }
    const next = json(labels);
    const effective = date === null ? r.date : (r.date === null ? date : Math.max(r.date, date));
    const changed = !r.known || r.labels !== next || r.date !== effective;
    port.exec("UPDATE msg SET labels = ?, known = 1, hist = ?, date = ? WHERE id = ?", next, h, effective, message.id);
    if (changed) { publish(port, message.id); labelsWritten(port, r.thread, labels, labelsOf(r)); }
    return { stale: false };
  });
}

export function applyGone(port, id, { now }) {
  return port.transaction(() => {
    port.exec("DELETE FROM verify WHERE id = ?", id);
    port.exec("DELETE FROM fetch WHERE id = ?", id);
    const r = row(port, id);
    if (r?.gone) return { cached: false };
    if (!r) port.exec("INSERT INTO msg (id, thread, gone, gone_at, first_gen) VALUES (?, '', 1, ?, ?)", id, now, generation(port));
    else { port.exec("UPDATE msg SET gone = 1, gone_at = ? WHERE id = ?", now, id); labelsWritten(port, r.thread, labelsOf(r)); }
    publish(port, id);
    return { cached: Boolean(r?.cached) };
  });
}

export function noteAction(port, ids, now, labels = []) {
  port.transaction(() => {
    for (const id of ids) if (validID(id)) queueVerify(port, id, "action", now, 0);
    if (labels.some((l) => validID(l) && !port.exec("SELECT 1 AS x FROM label WHERE id = ?", l).length)) setMeta(port, "labels_due", 1);
  });
}

export function check(port, ids, now) {
  return port.transaction(() => {
    let read = 0;
    for (const id of ids) {
      if (!validID(id)) continue;
      const r = row(port, id);
      if (r && (r.known || r.gone)) publish(port, id);
      else { queueVerify(port, id, "check", now); read++; }
    }
    return { read };
  });
}

const entryOf = (r) => r.gone
  ? { id: r.id, history: String(r.hist), deleted: true }
  : { id: r.id, thread: r.thread, history: String(r.hist), date: r.date, labels: labelsOf(r), ...(r.cached > 0 ? { content: true } : {}), ...(r.cached > 0 && r.text === 1 ? { text: true } : {}) };

export const INBOX_HEAD = `SELECT id, thread, hist, labels, date, gone, seq, cached,
    (SELECT state FROM text WHERE text.id = msg.id) AS text FROM msg INDEXED BY msg_inbox
    WHERE seq > 0 AND gone = 0 AND instr(labels, '"INBOX"') > 0 ORDER BY date DESC LIMIT ?`;

export function head(port, { limit }) {
  return { epoch: getMeta(port, "epoch"), cursor: "0", more: false, complete: complete(port), head: true,
    entries: port.exec(INBOX_HEAD, limit).map(entryOf) };
}

export function feed(port, { after, era = 0, limit }) {
  const horizon = Number(getMeta(port, "horizon") ?? 0), current = Number(getMeta(port, "era") ?? 0);
  if (after !== null && era < current && after < horizon) return { expired: true };
  const rows = port.exec(`SELECT id, thread, hist, labels, date, gone, seq, cached,
    (SELECT state FROM text WHERE text.id = msg.id) AS text FROM msg WHERE seq > ? ORDER BY seq LIMIT ?`, after ?? 0, limit);
  const seq = rows.length ? rows.at(-1).seq : after ?? 0;
  return {
    epoch: getMeta(port, "epoch"),
    cursor: current ? `${seq}-${current}` : String(seq),
    more: rows.length === limit,
    complete: complete(port),
    entries: rows.map(entryOf),
  };
}

export function contentState(port, id) {
  const r = row(port, id);
  return r && { gone: Boolean(r.gone), cached: r.cached, known: Boolean(r.known), labels: labelsOf(r), history: r.hist, thread: r.thread, date: r.date };
}
export function markCached(port, id, bytes, now) {
  return port.transaction(() => {
    const r = row(port, id);
    port.exec("UPDATE msg SET cached = MAX(cached, ?), used_at = ? WHERE id = ?", bytes, now, id);
    if (!r || r.gone || r.cached > 0 || !r.known) return false;
    publish(port, id);
    return true;
  });
}
export function touch(port, id, now) { port.exec("UPDATE msg SET used_at = ? WHERE id = ? AND cached > 0", now, id); }
export function uncache(port, id) {
  port.exec("UPDATE msg SET cached = 0, used_at = NULL WHERE id = ?", id);
  port.exec("DELETE FROM text WHERE id = ?", id);
  port.exec("DELETE FROM text_todo WHERE id = ?", id);
}
export function uncacheMany(port, ids) {
  const unique = [...new Set(ids)];
  if (!unique.length) return;
  port.transaction(() => {
    for (let i = 0; i < unique.length; i += 90) {
      const part = unique.slice(i, i + 90);
      const marks = part.map(() => "?").join(",");
      port.exec(`UPDATE msg SET cached = 0, used_at = NULL WHERE id IN (${marks})`, ...part);
      port.exec(`DELETE FROM text WHERE id IN (${marks})`, ...part);
      port.exec(`DELETE FROM text_todo WHERE id IN (${marks})`, ...part);
    }
  });
}

export function textQueue(port, id, parts) {
  port.exec("INSERT INTO text_todo (id, parts) VALUES (?, ?) ON CONFLICT (id) DO UPDATE SET parts = excluded.parts, tries = 0",
    id, parts === null ? null : JSON.stringify(parts));
}
export function textNext(port) {
  const r = port.exec("SELECT id, parts, tries FROM text_todo ORDER BY length(id) DESC, id DESC LIMIT 1")[0];
  return r ? { id: r.id, parts: r.parts === null ? null : JSON.parse(r.parts), tries: r.tries } : null;
}
export function textTried(port, id) { port.exec("UPDATE text_todo SET tries = tries + 1 WHERE id = ?", id); }
export function textProgress(port, id, parts) { port.exec("UPDATE text_todo SET parts = ? WHERE id = ?", JSON.stringify(parts), id); }
export function textDone(port, id, state, bytes = 0) {
  return port.transaction(() => {
    port.exec("DELETE FROM text_todo WHERE id = ?", id);
    const r = row(port, id);
    if (!r || r.gone || r.cached === 0) return false;
    port.exec("INSERT INTO text (id, state, bytes) VALUES (?, ?, ?) ON CONFLICT (id) DO UPDATE SET state = excluded.state, bytes = excluded.bytes", id, state, bytes);
    if (state === 1 && r.known) { publish(port, id); return true; }
    return false;
  });
}
export function textState(port, id) { return port.exec("SELECT state FROM text WHERE id = ?", id)[0]?.state ?? null; }

export function maintain(port, { now, unusedFor = 90 * DAY, limit = 500, keepSince = null }) {
  return port.transaction(() => {
    const gone = port.exec("SELECT id, seq, cached FROM msg WHERE gone = 1 AND gone_at < ? ORDER BY gone_at LIMIT ?", now - RETAIN_GONE, limit);
    const horizon = Math.max(Number(getMeta(port, "horizon") ?? 0), ...gone.map((r) => r.seq));
    for (const r of gone) port.exec("DELETE FROM msg WHERE id = ?", r.id);
    if (gone.length) { setMeta(port, "horizon", horizon); setMeta(port, "era", Number(getMeta(port, "era") ?? 0) + 1); }
    const unused = port.exec(`SELECT id FROM msg WHERE cached > 0 AND used_at < ?
      AND NOT (? IS NOT NULL AND date IS NOT NULL AND date >= ?) ORDER BY used_at LIMIT ?`, now - unusedFor, keepSince, keepSince, limit);
    for (const r of unused) uncache(port, r.id);
    return [...gone.filter((r) => r.cached).map((r) => r.id), ...unused.map((r) => r.id)];
  });
}

export function checkLabelAbsence(port, { label, listed, floor, now }) {
  return port.transaction(() => {
    const rows = port.exec("SELECT id, labels, hist FROM msg WHERE gone = 0 AND known = 1 AND hist <= ? AND labels LIKE ?", floor, `%"${label}"%`);
    let queued = 0;
    for (const r of rows) if (labelsOf(r).includes(label) && !listed.has(r.id)) { queueVerify(port, r.id, "label-check", now); queued++; }
    return queued;
  });
}

export function status(port) {
  const counts = port.exec(`SELECT COUNT(*) AS messages, SUM(known) AS known, SUM(gone) AS gone, SUM(cached > 0) AS cached, SUM(cached) AS bytes,
    (SELECT COUNT(*) FROM verify) AS verify, (SELECT COUNT(*) FROM fetch) AS fetch,
    (SELECT COUNT(*) FROM text_todo) AS textTodo, (SELECT COUNT(*) FROM text WHERE state = 1) AS textStored FROM msg`)[0];
  const scan = scanState(port);
  return { ...identity(port), checkpoint: checkpoint(port), complete: complete(port), scanning: scan ? scan.phase : null,
    head: Number(getMeta(port, "seq") ?? 0), fill: fillState(port), watchExpires: num(getMeta(port, "watch_expires")), counts: Object.fromEntries(Object.entries(counts).map(([k, v]) => [k, Number(v ?? 0)])) };
}

export function fillState(port) {
  const s = getMeta(port, "fill");
  return s ? JSON.parse(s) : { after: null, old: 0, done: null };
}
export function setFillState(port, state) { setMeta(port, "fill", JSON.stringify(state)); }

export function fillNext(port, { after = null, limit = 1 }) {
  const below = after === null ? "" : "AND (length(id), id) < (length(?), ?)";
  const args = after === null ? [limit] : [after, after, limit];
  return port.exec(`SELECT id, date, labels FROM msg INDEXED BY msg_fill WHERE cached = 0 AND gone = 0 ${below}
    ORDER BY length(id) DESC, id DESC LIMIT ?`, ...args);
}
export const fillSkips = (r, since) =>
  (r.labels !== null && (labelsOf(r).includes("SPAM") || labelsOf(r).includes("TRASH"))) || (since !== null && r.date !== null && r.date < since);

export function contentStates(port, ids, now = null) {
  if (!ids.length) return [];
  const unique = [...new Set(ids)];
  return port.transaction(() => {
    const rows = new Map();
    for (let i = 0; i < unique.length; i += 90) {
      const part = unique.slice(i, i + 90);
      const marks = part.map(() => "?").join(",");
      for (const r of port.exec(`SELECT id, thread, hist, labels, known, date, gone, cached FROM msg WHERE id IN (${marks})`, ...part)) {
        rows.set(r.id, r);
      }
    }
    const cachedIds = unique.filter((id) => {
      const r = rows.get(id);
      return r && !r.gone && r.cached > 0;
    });
    const texts = new Map();
    if (cachedIds.length) {
      for (let i = 0; i < cachedIds.length; i += 90) {
        const part = cachedIds.slice(i, i + 90);
        const marks = part.map(() => "?").join(",");
        for (const r of port.exec(`SELECT id, state, bytes FROM text WHERE id IN (${marks})`, ...part)) {
          texts.set(r.id, { state: r.state, bytes: r.bytes });
        }
      }
      if (now !== null) {
        for (let i = 0; i < cachedIds.length; i += 90) {
          const part = cachedIds.slice(i, i + 90);
          const marks = part.map(() => "?").join(",");
          port.exec(`UPDATE msg SET used_at = ? WHERE id IN (${marks}) AND cached > 0`, now, ...part);
        }
      }
    }
    return ids.map((id) => {
      const r = rows.get(id);
      if (!r) return { id, state: null };
      const text = texts.get(id) ?? null;
      return {
        id,
        state: {
          gone: Boolean(r.gone),
          cached: r.cached,
          known: Boolean(r.known),
          labels: labelsOf(r),
          history: r.hist,
          thread: r.thread,
          date: r.date,
          textState: text?.state ?? null,
          textBytes: text?.bytes ?? 0,
        },
      };
    });
  });
}

export function drop(port) {
  for (const table of ["meta", "msg", "mark", "verify", "fetch", "label", "snooze", "snooze_dirty", "sender_policy", "sender_policy_applied", "sender_seen", "text", "text_todo"]) port.exec(`DROP TABLE IF EXISTS ${table}`);
  banana.delete(port);
}

const banana = new WeakMap();
function bananaNames(port) {
  let names = banana.get(port);
  if (!names) {
    names = new Map(port.exec("SELECT id, name FROM label WHERE name = ? OR name LIKE ?", RETURNED, `${SNOOZED_PREFIX}%`).map((r) => [r.id, r.name]));
    banana.set(port, names);
  }
  return names;
}
const isBanana = (name) => name === RETURNED || (typeof name === "string" && name.startsWith(SNOOZED_PREFIX));

function labelsWritten(port, thread, ...lists) {
  if (!validID(thread)) return;
  const names = bananaNames(port);
  if (lists.some((l) => l.some((id) => names.has(id))) || port.exec("SELECT 1 AS x FROM snooze WHERE thread = ?", thread).length)
    port.exec("INSERT OR IGNORE INTO snooze_dirty (thread) VALUES (?)", thread);
}

function markCarriers(port, ids) {
  for (let i = 0; i < ids.length; i += 50) {
    const chunk = ids.slice(i, i + 50);
    const rows = port.exec(`SELECT DISTINCT thread FROM msg WHERE gone = 0 AND (${chunk.map(() => "labels LIKE ?").join(" OR ")})`,
      ...chunk.map((id) => `%${JSON.stringify(id)}%`));
    for (const r of rows) port.exec("INSERT OR IGNORE INTO snooze_dirty (thread) VALUES (?)", r.thread);
  }
}

export function noteLabel(port, label) {
  if (!validID(label?.id) || typeof label.name !== "string") return;
  port.transaction(() => {
    const before = port.exec("SELECT name FROM label WHERE id = ?", label.id)[0]?.name;
    port.exec("INSERT INTO label (id, name) VALUES (?, ?) ON CONFLICT (id) DO UPDATE SET name = excluded.name", label.id, label.name);
    banana.delete(port);
    if (before !== label.name && isBanana(label.name)) markCarriers(port, [label.id]);
  });
}

export function replaceLabels(port, labels) {
  const list = (Array.isArray(labels) ? labels : []).filter((l) => validID(l?.id) && typeof l.name === "string");
  port.transaction(() => {
    const before = new Map(port.exec("SELECT id, name FROM label").map((r) => [r.id, r.name]));
    port.exec("DELETE FROM label");
    for (const l of list) port.exec("INSERT OR REPLACE INTO label (id, name) VALUES (?, ?)", l.id, l.name);
    banana.delete(port);
    markCarriers(port, list.filter((l) => isBanana(l.name) && before.get(l.id) !== l.name).map((l) => l.id));
    setMeta(port, "labels_due", null);
  });
}
export function labelNames(port) { return new Map(port.exec("SELECT id, name FROM label").map((r) => [r.id, r.name])); }

export const SNOOZE_SETTLE = 60_000;

function rescheduleThread(port, thread, now) {
  const rows = port.exec("SELECT id, labels, date FROM msg WHERE thread = ? AND gone = 0", thread);
  const state = snoozeState(rows.map((r) => ({ id: r.id, labels: labelsOf(r), internalDate: r.date })), bananaNames(port));
  const before = port.exec("SELECT due, rule FROM snooze WHERE thread = ?", thread)[0];
  if (!state.facts.some((f) => f.snoozed.length || f.returned)) port.exec("DELETE FROM snooze WHERE thread = ?", thread);
  else if (state.due === null) port.exec(`INSERT INTO snooze (thread, due, rule) VALUES (?, NULL, NULL)
    ON CONFLICT (thread) DO UPDATE SET due = NULL, rule = NULL, tries = 0, retry_at = NULL`, thread);
  else {
    const due = state.rule === "wake" ? state.due
      : before?.rule === state.rule && before.due !== null ? Number(before.due) : now + SNOOZE_SETTLE;
    port.exec("INSERT INTO snooze (thread, due, rule) VALUES (?, ?, ?) ON CONFLICT (thread) DO UPDATE SET due = excluded.due, rule = excluded.rule",
      thread, due, state.rule);
  }
  port.exec("DELETE FROM snooze_dirty WHERE thread = ?", thread);
}
function flushDirty(port, now, limit = 500) {
  for (const r of port.exec("SELECT thread FROM snooze_dirty LIMIT ?", limit)) rescheduleThread(port, r.thread, now);
}
const EFFECTIVE = "MAX(due, COALESCE(retry_at, 0))";

export function snoozeNext(port, { now }) {
  return port.transaction(() => {
    flushDirty(port, now);
    return num(port.exec(`SELECT MIN(${EFFECTIVE}) AS at FROM snooze WHERE due IS NOT NULL`)[0]?.at);
  });
}
export function snoozeDue(port, { now, limit }) {
  return port.transaction(() => {
    flushDirty(port, now);
    return port.exec(`SELECT thread FROM snooze WHERE due IS NOT NULL AND ${EFFECTIVE} <= ? ORDER BY ${EFFECTIVE}, thread LIMIT ?`, now, limit).map((r) => r.thread);
  });
}
export function snoozeSettled(port, thread, now) {
  port.transaction(() => {
    rescheduleThread(port, thread, now);
    const r = port.exec("SELECT due, tries FROM snooze WHERE thread = ?", thread)[0];
    if (!r || r.due === null || r.due > now) return;
    const tries = Number(r.tries) + 1;
    port.exec("UPDATE snooze SET tries = ?, retry_at = ? WHERE thread = ?", tries, now + Math.min(60_000 * 2 ** (tries - 1), 60 * 60_000), thread);
  });
}
export function threadMessages(port, thread) { return port.exec("SELECT id FROM msg WHERE thread = ? AND gone = 0", thread).map((r) => r.id); }
