const snapshotTypes = new Set(["messaging.state", "messaging.thread"]);
const members = [...snapshotTypes].map(type => "'" + type + "'").join(",");
const encoder = new TextEncoder();
const size = (type, id, fields, clocks) =>
  128 + type.length + encoder.encode(id).length + encoder.encode(fields).length + encoder.encode(clocks).length;

const sqlSize = row => ["type", "id", "fields", "clocks"].map(column =>
  `length(CAST(${row}.${column} AS BLOB))`).join(" + ") + " + 128";

export function prepareSnapshotBudget(port) {
  port.exec(`CREATE TABLE IF NOT EXISTS snapshot_usage (type TEXT PRIMARY KEY, cutover INTEGER NOT NULL,
    entries INTEGER NOT NULL CHECK(entries>=0), bytes INTEGER NOT NULL CHECK(bytes>=0))`);
  for (const [op, old, next] of [["INSERT", false, true], ["UPDATE", true, true], ["DELETE", true, false]]) {
    const change = (row, sign) => `UPDATE snapshot_usage SET entries=entries${sign}1,
      bytes=bytes${sign}(${sqlSize(row)}) WHERE type=${row}.type AND cutover<${row}.seq;`;
    port.exec(`CREATE TRIGGER IF NOT EXISTS snapshot_${op} AFTER ${op} ON records
      WHEN ${next ? "NEW" : "OLD"}.type IN (${members}) BEGIN
      ${old ? change("OLD", "-") : ""}
      ${next ? change("NEW", "+") : ""}
      END`);
  }
}

export function snapshotUsage(port) {
  return port.exec(`SELECT type,cutover,entries,bytes FROM snapshot_usage WHERE type IN (${members})`);
}

export function snapshotBudget(port, limits, changes, head) {
  if (!limits || !changes.some(change => snapshotTypes.has(change?.type))) return null;
  const usage = new Map(snapshotUsage(port).map(row => [row.type, row]));
  for (const type of snapshotTypes) {
    if (usage.has(type)) continue;
    port.exec("INSERT INTO snapshot_usage(type,cutover,entries,bytes) VALUES(?,?,0,0)", type, head);
    usage.set(type, { cutover: head, entries: 0, bytes: 0 });
  }
  const sizes = new Map();
  return {
    includes: type => snapshotTypes.has(type),
    fraction: () => Math.max(...[...usage.values()].map(row => Math.max(row.entries / limits.count, row.bytes / limits.bytes))),
    observe(key, row) {
      const meter = usage.get(row.type);
      if (meter && row.seq > meter.cutover) sizes.set(key, size(row.type, row.id, row.fields, row.clocks));
    },
    accept(key, type, id, fields, clocks, removing) {
      const meter = usage.get(type);
      const previous = sizes.get(key) ?? 0;
      const next = size(type, id, fields, clocks);
      const growth = next - previous;
      if (!removing && ((!previous && meter.entries >= limits.count) ||
          (growth > 0 && meter.bytes + growth > limits.bytes))) return false;
      if (!previous) meter.entries++;
      meter.bytes += growth;
      sizes.set(key, next);
      return true;
    },
  };
}
