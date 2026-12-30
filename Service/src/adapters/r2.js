import { R2_DELETE_CHUNK } from "../pool.js";

export function r2Blobs(bucket) {
  return {
    async put(key, body, { sha256, length }) {
      const transfer = new AbortController();
      try {
        if (length === undefined) await bucket.put(key, body, { sha256 });
        else {
          const sized = new FixedLengthStream(length);
          await Promise.all([body.pipeTo(sized.writable, { signal: transfer.signal }),
            bucket.put(key, sized.readable, { sha256 })]);
        }
        return true;
      }
      catch (error) {
        transfer.abort();
        if (/sha-?256|checksum|digest|fixed.length|too (many|few) bytes/i.test(String(error?.message))) return false;
        throw error;
      }
    },
    async get(key) {
      const object = await bucket.get(key);
      return object && { body: object.body, size: object.size };
    },
    async head(key) {
      const object = await bucket.head(key);
      return object && { size: object.size };
    },
    async move(from, to) {
      const object = await bucket.get(from);
      if (!object) return;
      await bucket.put(to, object.body);
      await bucket.delete(from);
    },
    delete: (key) => bucket.delete(key),
    async deleteMany(keys) {
      const list = Array.isArray(keys) ? keys : [...keys];
      for (let i = 0; i < list.length; i += R2_DELETE_CHUNK) {
        await bucket.delete(list.slice(i, i + R2_DELETE_CHUNK));
      }
    },
    async list(prefix, limit = 200, after = "") {
      return (await bucket.list({ prefix, limit, ...(after ? {startAfter:after} : {}) })).objects.map((o) => o.key);
    },
  };
}
