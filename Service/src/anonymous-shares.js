// One address's share of a day's anonymous writes (migration 0035). The global daily caps protect
// the store; these keep one address from spending them for everyone.

import { sha256Hex } from "./crypto.js";

/** Per address per day: how many writes and how many bytes. */
export const SHARES = {
  report: { n: 20, bytes: 64 * 1024 * 1024 },
  diagnostics: { n: 200, bytes: 2 * 1024 * 1024 },
  usage: { n: 2000, bytes: 4 * 1024 * 1024 },
};

const dayOf = (t) => new Date(t).toISOString().slice(0, 10);

/**
 * Takes `n` writes of `bytes` from this address's share for today; false when they don't fit
 * (nothing is taken then). One statement, so two requests at once can't both take the last of it.
 */
export async function takeShare(deps, kind, address, n, bytes) {
  const statement = await shareStatement(deps,kind,address,n,bytes);
  if (!statement) return false;
  try { await deps.db.run(statement.sql,...statement.params); return true; }
  catch (error) { if (quotaError(error)) return false; throw error; }
}

export const quotaError = error => /daily_quota/.test(String(error?.message));

export function admission(kind, now, n, bytes, text, maxN, maxBytes, maxText = 0) {
  return {sql:"INSERT INTO anonymous_admission VALUES (?,?,?,?,?,?,?,?)",
    params:[kind,now-86_400_000,n,bytes,text,maxN,maxBytes,maxText]};
}

export async function shareStatement(deps, kind, address, n, bytes) {
  const limit = SHARES[kind];
  if (n > limit.n || bytes > limit.bytes) return null;
  const day = dayOf(deps.now());
  const who = (await sha256Hex(`anonymous-share|${deps.config.tokenKey}|${day}|${address}`)).slice(0,32);
  return {sql:`INSERT INTO anonymous_shares(day,kind,who,n,bytes) VALUES (?,?,?,?,?)
    ON CONFLICT(day,kind,who) DO UPDATE SET n=CASE WHEN n+excluded.n<=? AND bytes+excluded.bytes<=? THEN n+excluded.n ELSE -1 END,
      bytes=bytes+excluded.bytes`,params:[day,kind,who,n,bytes,limit.n,limit.bytes]};
}

/** The job: yesterday's shares go. */
export const forgetShares = (deps) => deps.db.run("DELETE FROM anonymous_shares WHERE day < ?", dayOf(deps.now()));
