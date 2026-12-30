import { test } from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { join } from "node:path";
import { setup, tempDir, DAY } from "./helpers.js";
import { r2Blobs } from "../src/adapters/r2.js";
import { fsBlobs } from "../src/adapters/blobs-fs.js";
import { ATTACHMENTS, blobKey, forgetOldReports, KEEP } from "../src/reports.js";
import { sweepSenderImages } from "../src/sender-images.js";
import { sweepMailParts } from "../src/mail-uploads.js";
import { runJob } from "../src/job.js";
import { sha256Hex } from "../src/crypto.js";
import { DB_BATCH_CHUNK, deleteBlobs, R2_DELETE_CHUNK } from "../src/pool.js";

function memoryR2Bucket() {
  const objects = new Map();
  const deleteCalls = [];
  const listCalls = [];
  return {
    objects,
    deleteCalls,
    listCalls,
    async put(key, body) {
      objects.set(key, body);
    },
    async get(key) {
      if (!objects.has(key)) return null;
      const body = objects.get(key);
      return { body, size: body?.byteLength ?? body?.length ?? 0 };
    },
    async head(key) {
      if (!objects.has(key)) return null;
      const body = objects.get(key);
      return { size: body?.byteLength ?? body?.length ?? 0 };
    },
    async delete(keys) {
      deleteCalls.push(keys);
      if (Array.isArray(keys)) {
        for (const k of keys) objects.delete(k);
      } else {
        objects.delete(keys);
      }
    },
    async list({ prefix = "", limit = 200, startAfter = "" } = {}) {
      listCalls.push({ prefix, limit, startAfter });
      const matched = [...objects.keys()]
        .filter((k) => k.startsWith(prefix) && (!startAfter || k > startAfter))
        .sort()
        .slice(0, limit);
      return { objects: matched.map((key) => ({ key })) };
    },
  };
}

function countDb(db) {
  const counts = { all: 0, first: 0, run: 0, batch: 0, batchSizes: [] };
  return {
    counts,
    total: () => counts.all + counts.first + counts.run + counts.batch,
    db: {
      async all(sql, ...params) { counts.all++; return db.all(sql, ...params); },
      async first(sql, ...params) { counts.first++; return db.first(sql, ...params); },
      async run(sql, ...params) { counts.run++; return db.run(sql, ...params); },
      async batch(list) {
        counts.batch++;
        counts.batchSizes.push(list.length);
        return db.batch(list);
      },
    },
  };
}

test("r2Blobs supports single-key delete and multi-key deleteMany chunked at 1,000 keys", async () => {
  const bucket = memoryR2Bucket();
  const blobs = r2Blobs(bucket);

  await bucket.put("single/a", new Uint8Array([1]));
  await blobs.delete("single/a");
  assert.equal(bucket.objects.has("single/a"), false);
  assert.deepEqual(bucket.deleteCalls, ["single/a"]);

  bucket.deleteCalls.length = 0;
  await blobs.deleteMany([]);
  assert.equal(bucket.deleteCalls.length, 0);

  const keys = Array.from({ length: 2350 }, (_, i) => `k/${String(i).padStart(4, "0")}`);
  for (const k of keys) await bucket.put(k, new Uint8Array([1]));
  assert.equal(bucket.objects.size, 2350);

  await blobs.deleteMany(keys);
  assert.equal(bucket.objects.size, 0);
  assert.deepEqual(bucket.deleteCalls.map((c) => c.length), [R2_DELETE_CHUNK, R2_DELETE_CHUNK, 350]);
  assert.ok(bucket.deleteCalls.every((c) => Array.isArray(c) && c.length <= R2_DELETE_CHUNK));
});

test("fsBlobs supports single-key delete and multi-key deleteMany above 1,000 keys", async () => {
  const dir = join(tempDir(), "blobs");
  const blobs = fsBlobs(dir);
  const bytes = new Uint8Array([1, 2, 3]);
  const digest = createHash("sha256").update(bytes).digest("hex");

  assert.equal(await blobs.put("one/a", bytes, { sha256: digest }), true);
  assert.ok(await blobs.head("one/a"));
  await blobs.delete("one/a");
  assert.equal(await blobs.head("one/a"), null);

  await blobs.deleteMany([]);

  const keys = Array.from({ length: 1050 }, (_, i) => `batch/k${String(i).padStart(4, "0")}`);
  for (const k of keys) {
    assert.equal(await blobs.put(k, bytes, { sha256: digest }), true);
  }
  await blobs.deleteMany(keys);
  for (const k of [keys[0], keys[500], keys[1049]]) {
    assert.equal(await blobs.head(k), null);
  }
  assert.deepEqual(await blobs.list("batch/", 2000), []);
});

test("deleteBlobs falls back to bounded runPool when blobs lacks deleteMany", async () => {
  let inFlight = 0;
  let maxInFlight = 0;
  const deleted = [];
  const legacyBlobs = {
    async delete(key) {
      inFlight++;
      if (inFlight > maxInFlight) maxInFlight = inFlight;
      await new Promise((resolve) => setTimeout(resolve, 10));
      deleted.push(key);
      inFlight--;
    },
  };
  const keys = Array.from({ length: 18 }, (_, i) => `legacy/${i}`);
  await deleteBlobs(legacyBlobs, [...keys, keys[0], ""], 4);
  assert.equal(deleted.length, 18);
  assert.equal(new Set(deleted).size, 18);
  assert.ok(maxInFlight > 1 && maxInFlight <= 4, `maxInFlight=${maxInFlight}`);
});

test("full-cap cleanup across forgetOldReports, sweepSenderImages, and sweepMailParts uses fewer than 40 round trips", async () => {
  const s = setup();
  const now = s.now();
  const bucket = memoryR2Bucket();
  const blobs = r2Blobs(bucket);
  const tracked = countDb(s.db);
  const deps = { ...s.deps, db: tracked.db, blobs };

  const attachmentNames = Object.keys(ATTACHMENTS);
  const attachmentsJson = JSON.stringify(attachmentNames.map((name) => ({ name, type: "text/plain", size: 1 })));

  for (let i = 0; i < 200; i++) {
    const trashKey = `reports/trash-${String(i).padStart(4, "0")}/gen/log`;
    await bucket.put(trashKey, new Uint8Array([1]));
    await s.db.run("INSERT INTO report_object_trash (object_key) VALUES (?)", trashKey);

    const id = `old-report-${String(i).padStart(4, "0")}`;
    const gen = `gen-${i}`;
    await s.db.run(
      `INSERT INTO problem_reports (id, received_at, kind, detector, signature, rating, platform, channel, variant, version, os, device, page, note, numbers, context, attachments, bytes, object_generation)
       VALUES (?, ?, 'problem', NULL, NULL, NULL, 'iphone', 'dev', 'beta', '1.0 (1)', '27.0', 'iPhone18,1', 'mail', NULL, '{}', '{}', ?, 8, ?)`,
      id, now - KEEP - 1000, attachmentsJson, gen,
    );
    for (const name of attachmentNames) {
      await bucket.put(blobKey(id, name, gen), new Uint8Array([1]));
    }
  }

  await s.db.run("INSERT INTO accounts (id, created_at) VALUES ('acc-1', ?)", now);
  for (let i = 0; i < 200; i++) {
    const trashKey = `senders/shared-v2/trash-${String(i).padStart(4, "0")}`;
    await bucket.put(trashKey, new Uint8Array([1]));
    await s.db.run("INSERT INTO sender_object_trash (object_key) VALUES (?)", trashKey);

    const sharedKey = `senders/shared/${String(i).padStart(64, "0")}`;
    await bucket.put(sharedKey, new Uint8Array([1]));
    if (i < 10) {
      await s.db.run("INSERT INTO sender_objects (image, object_key, touched_at) VALUES (?, ?, ?)", String(i).padStart(64, "0"), sharedKey, now);
    }

    const privateKey = `senders/u/acc-1/${String(i).padStart(64, "0")}`;
    await bucket.put(privateKey, new Uint8Array([1]));
    if (i < 10) {
      await s.db.run("INSERT INTO sender_private_objects (account_id, image, object_key, touched_at) VALUES ('acc-1', ?, ?, ?)", String(i).padStart(64, "0"), privateKey, now);
    }
  }

  for (let i = 0; i < 100; i++) {
    const op = `10000000-0000-4000-8000-${String(i).padStart(12, "0")}`;
    const hash = String(i).padStart(64, "a");
    await s.db.run("INSERT INTO mail_uploads VALUES ('acc-1', ?, ?, 1, 'ready', ?)", op, hash, now - 2 * DAY);
    const mailKey = `mail-pending/${await sha256Hex("acc-1")}/${op}/${hash}`;
    await bucket.put(mailKey, new Uint8Array([1]));
  }

  const deletedReports = await forgetOldReports(deps, now);
  assert.equal(deletedReports, 200);
  const reportIo = tracked.total() + bucket.deleteCalls.length + bucket.listCalls.length;

  await sweepSenderImages(deps, 200);
  const afterSenderIo = tracked.total() + bucket.deleteCalls.length + bucket.listCalls.length;
  const senderIo = afterSenderIo - reportIo;

  await sweepMailParts(deps);
  const totalIo = tracked.total() + bucket.deleteCalls.length + bucket.listCalls.length;
  const mailIo = totalIo - afterSenderIo;

  assert.ok(totalIo < 40, `expected < 40 total I/O calls, got ${totalIo} (reports=${reportIo}, sender=${senderIo}, mail=${mailIo})`);
  assert.ok(bucket.deleteCalls.every((c) => Array.isArray(c) && c.length <= R2_DELETE_CHUNK));
  assert.ok(tracked.counts.batchSizes.every((size) => size <= DB_BATCH_CHUNK));

  assert.equal(await s.count("report_object_trash"), 0);
  assert.equal(await s.count("problem_reports"), 0);
  assert.equal(await s.count("sender_object_trash"), 0);
  assert.equal(await s.count("mail_uploads"), 0);
  assert.equal(bucket.objects.size, 20, "only the 10 referenced shared and 10 referenced private legacy blobs remain");
});

test("R2 batch delete failures preserve D1 tracking rows and set runJob failure flags", async () => {
  const s = setup();
  const now = s.now();

  await s.db.run("INSERT INTO accounts (id, created_at) VALUES ('acc-1', ?)", now);
  await s.db.run("INSERT INTO report_object_trash (object_key) VALUES ('reports/r1/g1/log')");
  await s.db.run(
    `INSERT INTO problem_reports (id, received_at, kind, detector, signature, rating, platform, channel, variant, version, os, device, page, note, numbers, context, attachments, bytes, object_generation)
     VALUES ('old-rep-0001', ?, 'problem', NULL, NULL, NULL, 'iphone', 'dev', 'beta', '1.0 (1)', '27.0', 'iPhone18,1', 'mail', NULL, '{}', '{}', ?, 1, 'g1')`,
    now - KEEP - 1000, JSON.stringify([{ name: "log", type: "text/plain", size: 1 }]),
  );
  await s.db.run("INSERT INTO sender_object_trash (object_key) VALUES ('senders/shared-v2/t1')");
  await s.db.run("INSERT INTO mail_uploads VALUES ('acc-1', '10000000-0000-4000-8000-000000000001', ?, 1, 'ready', ?)", "a".repeat(64), now - 2 * DAY);

  const failingBlobs = {
    ...s.deps.blobs,
    async deleteMany() { throw new Error("r2 outage"); },
    async delete() { throw new Error("r2 outage"); },
  };
  const result = await runJob({ ...s.deps, blobs: failingBlobs });

  assert.equal(result.reportCleanupFailed, true);
  assert.equal(result.senderCleanupFailed, true);
  assert.equal(result.mailCleanupFailed, true);
  assert.equal(await s.count("report_object_trash"), 1);
  assert.equal(await s.count("problem_reports"), 1);
  assert.equal(await s.count("sender_object_trash"), 1);
  assert.equal(await s.count("mail_uploads"), 1);
  assert.equal((await s.db.first("SELECT state FROM mail_uploads")).state, "deleting");
});

test("sweepMailParts skips R2 and D1 deletion when conditional claim returns changes === 0", async () => {
  const s = setup();
  const now = s.now();
  const bucket = memoryR2Bucket();
  const blobs = r2Blobs(bucket);
  const account = "acc-cas";
  const staleAt = now - 2 * DAY;

  await s.db.run("INSERT INTO accounts (id, created_at) VALUES (?, ?)", account, now);
  const ops = Array.from({ length: 4 }, (_, i) => ({
    op: `20000000-0000-4000-8000-${String(i).padStart(12, "0")}`,
    hash: String(i).padStart(64, "b"),
  }));
  const keys = [];
  for (const { op, hash } of ops) {
    await s.db.run("INSERT INTO mail_uploads VALUES (?, ?, ?, 1, 'ready', ?)", account, op, hash, staleAt);
    const k = `mail-pending/${await sha256Hex(account)}/${op}/${hash}`;
    keys.push(k);
    await bucket.put(k, new Uint8Array([1]));
  }

  let intercepted = false;
  const wrappedDb = {
    all: (...args) => s.db.all(...args),
    first: (...args) => s.db.first(...args),
    run: (...args) => s.db.run(...args),
    async batch(list) {
      if (!intercepted && list[0]?.sql.includes("SET state='deleting'")) {
        intercepted = true;
        await s.db.run(
          "UPDATE mail_uploads SET updated_at = ? WHERE account_id = ? AND operation_id = ? AND chunk_hash = ?",
          now, account, ops[1].op, ops[1].hash,
        );
        await s.db.run(
          `INSERT INTO provider_operations (account_id, operation_id, google_sub, resource_key, request_hash, request_cipher, state, created_at, updated_at)
           VALUES (?, ?, 'sub-1', 'mail:draft', 'h', 'c', 'pending', ?, ?)`,
          account, ops[2].op, now, now,
        );
      }
      return s.db.batch(list);
    },
  };

  await sweepMailParts({ ...s.deps, db: wrappedDb, blobs });

  assert.equal(bucket.deleteCalls.length, 1);
  assert.deepEqual(bucket.deleteCalls[0], [keys[0], keys[3]]);
  assert.equal(bucket.objects.has(keys[0]), false);
  assert.equal(bucket.objects.has(keys[1]), true);
  assert.equal(bucket.objects.has(keys[2]), true);
  assert.equal(bucket.objects.has(keys[3]), false);

  const remaining = (await s.db.all("SELECT operation_id, state FROM mail_uploads ORDER BY operation_id"));
  assert.deepEqual(remaining, [
    { operation_id: ops[1].op, state: "ready" },
    { operation_id: ops[2].op, state: "ready" },
  ]);
});

test("batched cleanup json_each queries use primary or covering indexes", async () => {
  const s = setup();
  const plan = async (sql, ...args) => (await s.db.all("EXPLAIN QUERY PLAN " + sql, ...args)).map((r) => r.detail).join("\n");
  const sample = JSON.stringify(["k1", "k2"]);
  const checks = [
    ["report_object_trash delete", "DELETE FROM report_object_trash WHERE object_key IN (SELECT value FROM json_each(?))", [sample], /SEARCH report_object_trash USING (?:COVERING )?INDEX sqlite_autoindex_report_object_trash_1/],
    ["problem_reports delete", "DELETE FROM problem_reports WHERE id IN (SELECT value FROM json_each(?))", [sample], /SEARCH problem_reports USING (?:COVERING )?INDEX sqlite_autoindex_problem_reports_1/],
    ["sender_object_trash delete", "DELETE FROM sender_object_trash WHERE object_key IN (SELECT value FROM json_each(?))", [sample], /SEARCH sender_object_trash USING (?:COVERING )?INDEX sqlite_autoindex_sender_object_trash_1/],
    ["sender_objects lookup", "SELECT object_key FROM sender_objects WHERE object_key IN (SELECT value FROM json_each(?))", [sample], /SEARCH sender_objects USING COVERING INDEX/],
    ["sender_private_objects lookup", "SELECT object_key FROM sender_private_objects WHERE object_key IN (SELECT value FROM json_each(?))", [sample], /SEARCH sender_private_objects USING COVERING INDEX/],
  ];
  for (const [label, sql, args, pattern] of checks) {
    const out = await plan(sql, ...args);
    assert.match(out, pattern, `${label}: ${out}`);
    assert.doesNotMatch(out, /\bSCAN\s+(?:report_object_trash|problem_reports|sender_object_trash|sender_objects|sender_private_objects)\b/, `${label} must not scan table: ${out}`);
  }
});
