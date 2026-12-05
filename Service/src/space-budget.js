// Account-owned SQLite storage. Both adapters install the same counters in the space transaction.
export function spaceLimits(env = {}) {
  function limit(name, fallback) {
    if (env[name] == null || env[name] === "") return fallback;
    const n = Number(env[name]);
    if (!Number.isSafeInteger(n) || n < 1) throw new Error("invalid " + name);
    return n;
  }
  return {
    blobBytes: limit("SPACE_BLOB_BYTES", 20 * 1024 ** 3),
    blobCount: limit("SPACE_BLOB_COUNT", 100_000),
    historyBytes: limit("SPACE_HISTORY_BYTES", 1024 ** 3),
    historyCount: limit("SPACE_HISTORY_COUNT", 1_000_000),
  };
}

const historySize = prefix => ["type", "id", "device", "before", "after"]
  .map(column => `COALESCE(length(CAST(${prefix}${column} AS BLOB)),0)`).join(" + ") + " + 32";

export function prepareBudget(port) {
  port.exec("CREATE TABLE IF NOT EXISTS space_usage (singleton INTEGER PRIMARY KEY CHECK(singleton=1), files INTEGER, file_bytes INTEGER, edits INTEGER, edit_bytes INTEGER)");
  port.exec(`CREATE TABLE IF NOT EXISTS space_usage_backfill (singleton INTEGER PRIMARY KEY CHECK(singleton=1),
    history_after INTEGER NOT NULL, history_end INTEGER NOT NULL, blob_after TEXT NOT NULL, blob_end TEXT NOT NULL)`);
  if (!port.exec("SELECT 1 FROM space_usage WHERE singleton=1").length) {
    port.exec("INSERT INTO space_usage VALUES(1,0,0,0,0)");
    const { history, blob } = port.exec(`SELECT coalesce((SELECT max(seq) FROM history),0) history,
      coalesce((SELECT max(sha) FROM blobs),'') blob`)[0];
    if (history || blob) port.exec("INSERT INTO space_usage_backfill VALUES (1,0,?,'',?)", history, blob);
  }
  for (const [op, sign, row] of [["insert", "+", "NEW"], ["delete", "-", "OLD"]]) {
    port.exec(`CREATE TRIGGER IF NOT EXISTS space_budget_blob_${op} AFTER ${op} ON blobs
      WHEN NOT EXISTS (SELECT 1 FROM space_usage_backfill WHERE ${row}.sha>blob_after AND ${row}.sha<=blob_end) BEGIN
      UPDATE space_usage SET files=files${sign}1,file_bytes=file_bytes${sign}${row}.size WHERE singleton=1; END`);
    port.exec(`CREATE TRIGGER IF NOT EXISTS space_budget_history_${op} AFTER ${op} ON history
      WHEN NOT EXISTS (SELECT 1 FROM space_usage_backfill WHERE ${row}.seq>history_after AND ${row}.seq<=history_end) BEGIN
      UPDATE space_usage SET edits=edits${sign}1,edit_bytes=edit_bytes${sign}(${historySize(row + ".")}) WHERE singleton=1; END`);
  }
  port.exec("CREATE TABLE IF NOT EXISTS recycled_files(sha TEXT PRIMARY KEY,size INTEGER NOT NULL,expires INTEGER)");
  port.exec("CREATE INDEX IF NOT EXISTS recycled_expiry ON recycled_files(expires,sha) WHERE expires IS NOT NULL");
  port.exec("CREATE TABLE IF NOT EXISTS recycled_usage(singleton INTEGER PRIMARY KEY,files INTEGER NOT NULL,bytes INTEGER NOT NULL)");
  if (!port.exec("SELECT 1 FROM recycled_usage WHERE singleton=1").length) port.exec("INSERT INTO recycled_usage VALUES(1,0,0)");
  port.exec(`CREATE TRIGGER IF NOT EXISTS recycled_file_insert AFTER INSERT ON recycled_files BEGIN
    UPDATE recycled_usage SET files=files+1, bytes=bytes+NEW.size WHERE singleton=1; END`);
  port.exec(`CREATE TRIGGER IF NOT EXISTS recycled_file_delete AFTER DELETE ON recycled_files BEGIN
    UPDATE recycled_usage SET files=files-1, bytes=bytes-OLD.size WHERE singleton=1; END`);
  port.exec(`CREATE TRIGGER IF NOT EXISTS blob_budget_retire AFTER DELETE ON blobs BEGIN
    INSERT OR IGNORE INTO recycled_files(sha,size) VALUES(OLD.sha,OLD.size); END`);
  port.exec(`CREATE TRIGGER IF NOT EXISTS blob_budget_restore AFTER INSERT ON blobs BEGIN
    DELETE FROM recycled_files WHERE sha=NEW.sha; END`);
  port.exec("CREATE TABLE IF NOT EXISTS blob_uploads (sha TEXT PRIMARY KEY, lease TEXT NOT NULL, size INTEGER NOT NULL, expires INTEGER NOT NULL)");
  port.exec("CREATE INDEX IF NOT EXISTS blob_upload_expiry ON blob_uploads(expires)");
  port.exec("CREATE TABLE IF NOT EXISTS upload_usage(singleton INTEGER PRIMARY KEY,files INTEGER NOT NULL,bytes INTEGER NOT NULL)");
  if (!port.exec("SELECT 1 FROM upload_usage WHERE singleton=1").length) {
    port.exec(`INSERT INTO upload_usage SELECT 1,count(*),coalesce(sum(size),0) FROM blob_uploads u
      WHERE NOT EXISTS (SELECT 1 FROM recycled_files r WHERE r.sha=u.sha)`);
  }
  for (const [op, sign, opposite, row] of [["insert", "+", "-", "NEW"], ["delete", "-", "+", "OLD"]]) {
    port.exec(`CREATE TRIGGER IF NOT EXISTS upload_budget_${op} AFTER ${op} ON blob_uploads
      WHEN NOT EXISTS (SELECT 1 FROM recycled_files WHERE sha=${row}.sha) BEGIN
      UPDATE upload_usage SET files=files${sign}1,bytes=bytes${sign}${row}.size WHERE singleton=1; END`);
    // A restore already paid for the bytes while they were in the recycle bin. If the
    // retention period ends first, move the charge to its still-live reservation.
    port.exec(`CREATE TRIGGER IF NOT EXISTS recycled_upload_${op} AFTER ${op} ON recycled_files
      WHEN EXISTS (SELECT 1 FROM blob_uploads WHERE sha=${row}.sha) BEGIN
      UPDATE upload_usage SET files=files${opposite}1,
        bytes=bytes${opposite}(SELECT size FROM blob_uploads WHERE sha=${row}.sha) WHERE singleton=1; END`);
  }
}

// Called inside the space transaction. Existing large histories remain readable during migration.
// A withdrawal can remove rows on either side of a watermark. The triggers count only its finished side.
export function advanceBudget(port) {
  const cursor = port.exec("SELECT * FROM space_usage_backfill WHERE singleton=1")[0];
  if (!cursor) return true;
  const history = port.exec(`SELECT max(seq) last, count(*) n, coalesce(sum(size),0) bytes
    FROM (SELECT seq, ${historySize("")} size FROM history WHERE seq>? AND seq<=? ORDER BY seq LIMIT 64)`,
    cursor.history_after, cursor.history_end)[0];
  const files = port.exec(`SELECT max(sha) last, count(*) n, coalesce(sum(size),0) bytes
    FROM (SELECT sha,size FROM blobs WHERE sha>? AND sha<=? ORDER BY sha LIMIT 64)`,
    cursor.blob_after, cursor.blob_end)[0];
  port.exec(`UPDATE space_usage SET files=files+?,file_bytes=file_bytes+?,edits=edits+?,edit_bytes=edit_bytes+?
    WHERE singleton=1`, files.n, files.bytes, history.n, history.bytes);
  const historyAfter = history.n < 64 ? cursor.history_end : history.last;
  const blobAfter = files.n < 64 ? cursor.blob_end : files.last;
  if (historyAfter === cursor.history_end && blobAfter === cursor.blob_end) {
    port.exec("DELETE FROM space_usage_backfill WHERE singleton=1");
    return true;
  }
  port.exec("UPDATE space_usage_backfill SET history_after=?, blob_after=? WHERE singleton=1", historyAfter, blobAfter);
  return false;
}

export function blobFits(port, size, limits, exceptSha) {
  const row = port.exec(`SELECT u.files+r.files+p.files files,u.file_bytes+r.bytes+p.bytes bytes,
      (SELECT size FROM blob_uploads WHERE sha=?) previous, (SELECT size FROM recycled_files WHERE sha=?) reclaim
    FROM space_usage u JOIN recycled_usage r USING(singleton) JOIN upload_usage p USING(singleton)
    WHERE singleton=1`, exceptSha, exceptSha)[0];
  if (row.reclaim != null) return size === row.reclaim;
  const otherFiles = row.files - (row.previous == null ? 0 : 1);
  return otherFiles < limits.blobCount && row.bytes - (row.previous ?? 0) + size <= limits.blobBytes;
}
