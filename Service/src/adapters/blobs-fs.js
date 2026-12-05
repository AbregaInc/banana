// deps.blobs on Node: files in a directory, one per key (`s/<space>/<sha>`, `trash/<space>/<sha>`).
// The same calls as adapters/r2.js. A put streams to a temporary file while hashing it, and only a
// body whose SHA-256 matches is kept.

import { createHash } from "node:crypto";
import { createReadStream, createWriteStream, mkdirSync, readdirSync, renameSync, rmSync, statSync, utimesSync } from "node:fs";
import { dirname, join, relative, sep } from "node:path";
import { Readable } from "node:stream";
import { pipeline } from "node:stream/promises";

const KEY = /^(?:[A-Za-z0-9_-]+\/)*[A-Za-z0-9_-]+$/;

/** @param {string} dir */
export function fsBlobs(dir) {
  mkdirSync(dir, { recursive: true });
  const path = (key) => {
    if (!KEY.test(key)) throw new Error("bad blob key");
    return join(dir, ...key.split("/"));
  };
  const size = (file) => { try { return statSync(file).size; } catch { return null; } };
  let temp = 0;

  return {
    /** @param {ReadableStream|AsyncIterable<Uint8Array>} body */
    async put(key, body, { sha256, length }) {
      // Bytes in hand (a problem report's files) as one chunk, as R2 takes them.
      if (body instanceof Uint8Array) body = [body];
      const file = path(key);
      mkdirSync(dirname(file), { recursive: true });
      const part = `${file}.part-${process.pid}-${++temp}`;
      const hash = createHash("sha256");
      try {
        let written = 0;
        await pipeline(body, async function* (source) {
          for await (const chunk of source) {
            written += chunk.byteLength;
            if (length !== undefined && written > length) throw new RangeError("blob length");
            hash.update(chunk);
            yield chunk;
          }
        }, createWriteStream(part));
        if ((length !== undefined && written !== length) || hash.digest("hex") !== sha256) { rmSync(part, { force: true }); return false; }
        renameSync(part, file);
        return true;
      } catch (error) {
        rmSync(part, { force: true });
        if (error instanceof RangeError && error.message === "blob length") return false;
        throw error;
      }
    },
    async get(key) {
      const file = path(key);
      const n = size(file);
      return n === null ? null : { body: Readable.toWeb(createReadStream(file)), size: n };
    },
    async head(key) {
      const n = size(path(key));
      return n === null ? null : { size: n };
    },
    async move(from, to) {
      const source = path(from);
      if (size(source) === null) return;
      const target = path(to);
      mkdirSync(dirname(target), { recursive: true });
      renameSync(source, target);
      // The trash's 30 days count from the move, as R2's copy is new when it lands there.
      const now = new Date();
      utimesSync(target, now, now);
    },
    async delete(key) { rmSync(path(key), { force: true }); },
    async expireTrash(through, after, limit) {
      const keys = await this.list("trash/",limit,after);
      for (const key of keys) {
        const file = path(key);
        try { if (statSync(file).mtimeMs <= through) rmSync(file); }
        catch (error) { if (error.code !== "ENOENT") throw error; }
      }
      return keys.length === limit ? keys.at(-1) : "";
    },
    async list(prefix, limit = 200, after = "") {
      if (prefix && !KEY.test(prefix.endsWith("/") ? prefix.slice(0, -1) : prefix)) throw new Error("bad blob prefix");
      const out = [];
      const parent = prefix.slice(0, prefix.lastIndexOf("/") + 1);
      const walk = folder => {
        let entries;
        try { entries = readdirSync(folder, {withFileTypes:true}); }
        catch (error) { if (error.code === "ENOENT") return; throw error; }
        const name = entry => entry.name + (entry.isDirectory() ? "/" : "");
        for (const entry of entries.sort((a,b) => name(a) < name(b) ? -1 : 1)) {
          if (out.length >= limit) break;
          const full = join(folder, entry.name);
          const key = relative(dir, full).split(sep).join("/");
          if (!key.startsWith(prefix) || entry.name.includes(".part-")) continue;
          if (entry.isDirectory()) {
            if (!after || key + "/" > after || after.startsWith(key + "/")) walk(full);
          } else if (entry.isFile() && key > after) out.push(key);
        }
      };
      walk(join(dir, parent));
      return out;
    },
  };
}
