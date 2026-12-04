import { purposeHmac } from "./derived-keys.js";

export const SHARES = {
  report: { n: 20, bytes: 64 * 1024 * 1024 },
  diagnostics: { n: 200, bytes: 2 * 1024 * 1024 },
  usage: { n: 2000, bytes: 4 * 1024 * 1024 },
};

const dayOf = (t) => new Date(t).toISOString().slice(0, 10);

export async function takeShare(deps, kind, address, n, bytes) {
  const limit = SHARES[kind];
  if (n > limit.n || bytes > limit.bytes) return false;
  const day = dayOf(deps.now());
  const who = (await purposeHmac(deps.config.tokenKey, "anonymous share", `${day}|${address}`)).slice(0, 32);
  const r = await deps.db.run(
    `INSERT INTO anonymous_shares (day, kind, who, n, bytes) VALUES (?, ?, ?, ?, ?)
     ON CONFLICT (day, kind, who) DO UPDATE SET n = anonymous_shares.n + excluded.n, bytes = anonymous_shares.bytes + excluded.bytes
     WHERE anonymous_shares.n + excluded.n <= ? AND anonymous_shares.bytes + excluded.bytes <= ?`,
    day, kind, who, n, bytes, limit.n, limit.bytes);
  return r.changes > 0;
}

export const forgetShares = (deps) => deps.db.run("DELETE FROM anonymous_shares WHERE day < ?", dayOf(deps.now()));
