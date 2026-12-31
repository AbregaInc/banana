export const MAX_GOOGLE_CONCURRENCY = 6;
export const DEFAULT_GOOGLE_CONCURRENCY = 6;
export const DEFAULT_MAILBOX_ARM_CONCURRENCY = 8;
export const DB_BATCH_CHUNK = 50;
export const R2_DELETE_CHUNK = 1000;
export const DEFAULT_BLOB_DELETE_CONCURRENCY = 8;

export function clampConcurrency(value, fallback, max = Infinity) {
  const parsed = Math.floor(Number(value));
  const chosen = Number.isFinite(parsed) && parsed >= 1 ? parsed : fallback;
  return Math.min(Math.max(1, chosen), max);
}

export async function runPool(items, concurrency, worker) {
  const list = Array.isArray(items) ? items : [...items];
  const limit = Math.max(1, Math.floor(Number(concurrency) || 1));
  const count = Math.min(limit, list.length);
  if (!count) return;
  let next = 0;
  let hasError = false;
  let firstError = null;
  await Promise.all(Array.from({ length: count }, async () => {
    while (!hasError && next < list.length) {
      const index = next++;
      try {
        await worker(list[index], index);
      } catch (error) {
        if (!hasError) {
          hasError = true;
          firstError = error;
        }
      }
    }
  }));
  if (hasError) throw firstError;
}

export async function batchInChunks(db, statements, chunkSize = DB_BATCH_CHUNK) {
  const size = Math.max(1, Math.floor(Number(chunkSize) || DB_BATCH_CHUNK));
  const results = [];
  for (let i = 0; i < statements.length; i += size) {
    const chunk = await db.batch(statements.slice(i, i + size));
    if (Array.isArray(chunk)) results.push(...chunk);
  }
  return results;
}

export async function deleteBlobs(blobs, keys, concurrency = DEFAULT_BLOB_DELETE_CONCURRENCY) {
  const list = [...new Set(keys)].filter(Boolean);
  if (!list.length) return;
  if (typeof blobs.deleteMany === "function") {
    for (let i = 0; i < list.length; i += R2_DELETE_CHUNK) {
      await blobs.deleteMany(list.slice(i, i + R2_DELETE_CHUNK));
    }
    return;
  }
  await runPool(list, concurrency, (key) => blobs.delete(key));
}
