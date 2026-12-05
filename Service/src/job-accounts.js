/** Rotate before limiting work within any one account. The persisted cursor also rotates across process restarts. */
export async function jobAccounts(db, name, limit, accountsAfter) {
  const cursor = await db.first("SELECT account_id FROM job_cursors WHERE name = ?", name);
  const after = cursor?.account_id ?? "";
  const rows = await accountsAfter(after, limit);
  if (after && rows.length < limit) {
    const wrapped = await accountsAfter("", limit - rows.length);
    rows.push(...wrapped.filter(row => row.account_id <= after));
  }
  return rows.map(row => row.account_id);
}

export async function advanceJobCursor(db, name, lastAccount) {
  if (lastAccount !== undefined) await db.run(`INSERT INTO job_cursors(name,account_id) VALUES(?,?)
    ON CONFLICT(name) DO UPDATE SET account_id=excluded.account_id`, name, lastAccount);
}
