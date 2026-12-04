export function r2Blobs(bucket) {
  return {
    async put(key, body, { sha256 }) {
      try { await bucket.put(key, body, { sha256 }); return true; }
      catch (error) {
        if (/sha-?256|checksum|digest/i.test(String(error?.message))) return false;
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
    async list(prefix, limit = 200) {
      return (await bucket.list({ prefix, limit })).objects.map((o) => o.key);
    },
  };
}
