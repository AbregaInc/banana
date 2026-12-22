import { stillTrashed, takeTrash, trashList, untakeTrash } from "./space.js";

export const TRASH_BATCH = 200;
export const TRASH_CONCURRENCY = 6;
const DAY = 24 * 60 * 60 * 1000;
const NEXT_BATCH = 1000;
const RETRY_FIRST = 60 * 1000;
const RETRY_MOST = 60 * 60 * 1000;

async function runBounded(items, concurrency, fn) {
  if (!items.length) return;
  const workerCount = Math.min(items.length, Math.max(1, Math.floor(Number(concurrency) || 1)));
  let index = 0;
  let failed = false;
  let firstError = null;
  async function worker() {
    while (!failed && index < items.length) {
      const item = items[index++];
      try {
        await fn(item);
      } catch (error) {
        if (!failed) {
          failed = true;
          firstError = error;
        }
        return;
      }
    }
  }
  await Promise.all(Array.from({ length: workerCount }, worker));
  if (failed) throw firstError;
}

export async function trashBatch(port, blobs, limit = TRASH_BATCH, at = Date.now(), concurrency = TRASH_CONCURRENCY) {
  const { space, wiping, shas } = trashList(port, limit);
  if (!space) return { moved: 0, more: false, wiped: false, wipingSince: null };
  if (wiping !== null) {
    const keys = await blobs.list(`s/${space}/`, limit);
    await runBounded(keys, concurrency, (key) => blobs.move(key, `trash/${key.slice(2)}`));
    return { moved: keys.length, more: keys.length > 0, wiped: keys.length === 0, wipingSince: wiping };
  }
  let moved = 0;
  await runBounded(shas, concurrency, async (sha) => {
    if (!takeTrash(port, sha, at)) return;
    try { await blobs.move(`s/${space}/${sha}`, `trash/${space}/${sha}`); }
    catch (error) { untakeTrash(port, sha); throw error; }
    moved++;
    if (!stillTrashed(port, sha)) await blobs.move(`trash/${space}/${sha}`, `s/${space}/${sha}`);
  });
  return { moved, more: shas.length === limit, wiped: false, wipingSince: null };
}

const failures = new WeakMap();

export async function trashStep(port, blobs, { now, limit = TRASH_BATCH, log = console.log, concurrency = TRASH_CONCURRENCY }) {
  try {
    const r = await trashBatch(port, blobs, limit, now, concurrency);
    failures.delete(port);
    if (r.wipingSince !== null && now - r.wipingSince > DAY) {
      log(`trash: ALERT a space wipe started ${Math.round((now - r.wipingSince) / DAY)} day(s) ago is still moving blobs`);
    }
    return { next: r.more ? now + NEXT_BATCH : null, wiped: r.wiped };
  } catch (error) {
    const n = (failures.get(port) ?? 0) + 1;
    failures.set(port, n);
    log(`trash: batch failed (${error.name}), try ${n}`);
    return { next: now + Math.min(RETRY_FIRST * 2 ** (n - 1), RETRY_MOST), wiped: false };
  }
}
