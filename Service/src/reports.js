
import { admission, quotaError, shareStatement } from "./anonymous-shares.js";
import { deleteBlobs } from "./pool.js";
import { CHANNELS, PLATFORMS } from "./usage.js";

export const KINDS = ["problem", "spike", "rating"];
export const DETECTORS = ["storm", "cpu", "power", "memory", "hang",
  "metrickit-crash", "metrickit-hang", "metrickit-cpu", "metrickit-disk"];
export const VARIANTS = ["stable", "beta"];
export const PAGES = ["plan", "mail", "workouts", "sleep", "trends", "nutrition", "notes", "routines", "library",
  "review", "assistant", "settings", "other"];

export const ATTACHMENTS = {
  screenshot: { types: ["image/jpeg", "image/png"], most: 3 * 1024 * 1024 },
  log: { types: ["text/plain"], most: 256 * 1024 },
  stack: { types: ["text/plain", "application/json"], most: 256 * 1024 },
  "mail-html": { types: ["text/html"], most: 2560 * 1024 },
  "mail-prepared": { types: ["application/json"], most: 2560 * 1024 },
  "mail-plain": { types: ["text/plain"], most: 2560 * 1024 },
  ai: { types: ["application/json"], most: 512 * 1024 },
  metrickit: { types: ["application/json"], most: 256 * 1024 },
};
export const MOST_BODY = 12 * 1024 * 1024;
export const MOST_CONTEXT = 32 * 1024;
export const MOST_NOTE = 4000;
export const MOST_PER_DAY = 5000;
export const MOST_BYTES_PER_DAY = 2 * 1024 * 1024 * 1024;
export const MOST_ROW_TEXT_PER_DAY = 8 * 1024 * 1024;
export const KEEP = 90 * 24 * 60 * 60 * 1000;

const ID = /^[A-Za-z0-9-]{8,64}$/;
const SHORT = /^[\x20-\x7E]{1,80}$/;
const word = (value, list) => (typeof value === "string" && list.includes(value) ? value : null);
const CONTROL = /[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u202a-\u202e\u2066-\u2069\ufeff]/;
const short = (value) => (typeof value === "string" && SHORT.test(value) ? value : null);

function base64Bytes(text) {
  if (typeof text !== "string" || !/^[A-Za-z0-9+/]*={0,2}$/.test(text) || text.length % 4 !== 0) return null;
  const binary = atob(text);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
  return bytes;
}

function fact(v) {
  if (typeof v === "number") return Number.isFinite(v) ? v : undefined;
  if (typeof v === "boolean") return v;
  if (typeof v === "string") return v.length <= 2000 ? v : undefined;
  if (Array.isArray(v) && v.length <= 200 && v.every((x) => typeof x === "string" && x.length <= 200)) return v;
  return undefined;
}

function facts(value, most = 40) {
  if (value === undefined || value === null) return {};
  if (typeof value !== "object" || Array.isArray(value)) return null;
  const out = {};
  for (const [key, v] of Object.entries(value).slice(0, most)) {
    if (!/^[A-Za-z0-9_.-]{1,40}$/.test(key)) return null;
    const kept = fact(v);
    if (kept === undefined) return null;
    out[key] = kept;
  }
  return out;
}

export const LEFT_OUT = "leftOut";

function fittedFacts(value, most = 40) {
  if (value === undefined || value === null) return {};
  if (typeof value !== "object" || Array.isArray(value)) return { [LEFT_OUT]: ["*"] };
  const out = {};
  const leftOut = [];
  for (const [key, v] of Object.entries(value)) {
    const named = /^[A-Za-z0-9_.-]{1,40}$/.test(key);
    if (!named || Object.keys(out).length >= most - 1) { leftOut.push(named ? key : "?"); continue; }
    const whole = fact(v);
    if (whole !== undefined) { out[key] = whole; continue; }
    leftOut.push(key);
    if (Array.isArray(v)) {
      const fitting = v.filter((x) => typeof x === "string" && x.length <= 200).slice(0, 200);
      if (fitting.length) out[key] = fitting;
    } else if (typeof v === "string") out[key] = v.slice(0, 2000);
  }
  if (leftOut.length) out[LEFT_OUT] = [...new Set(leftOut)].slice(0, 200);
  return out;
}

export function parseReport(body) {
  if (!body || typeof body !== "object") return null;
  const id = typeof body.id === "string" && ID.test(body.id) ? body.id : null;
  const kind = word(body.kind, KINDS);
  const platform = word(body.platform, PLATFORMS);
  const channel = word(body.channel, CHANNELS);
  const variant = word(body.variant, VARIANTS);
  const version = typeof body.version === "string" && /^[0-9.]{1,12} \([0-9]{1,6}\)$/.test(body.version) ? body.version : null;
  const os = typeof body.os === "string" && /^[0-9]{1,3}(\.[0-9]{1,3}){0,2}$/.test(body.os) ? body.os : null;
  const device = short(body.device);
  const page = word(body.page, PAGES);
  if (!id || !kind || !platform || !channel || !variant || !version || !os || !device || !page) return null;

  const detector = body.detector === undefined || body.detector === null ? null : word(body.detector, DETECTORS);
  if (kind === "spike" && !detector) return null;
  if (kind !== "spike" && detector) return null;
  const rating = body.rating === undefined || body.rating === null ? null : word(body.rating, ["up", "down"]);
  if ((kind === "rating") !== (rating !== null)) return null;
  const signature = body.signature === undefined || body.signature === null ? null
    : (typeof body.signature === "string" && body.signature.length <= 300 && !CONTROL.test(body.signature) ? body.signature : undefined);
  if (signature === undefined) return null;
  const note = body.note === undefined || body.note === null || body.note === "" ? null
    : (typeof body.note === "string" && body.note.length <= MOST_NOTE && !CONTROL.test(body.note.replace(/[\n\t]/g, "")) ? body.note : undefined);
  if (note === undefined) return null;

  const personal = kind === "problem";
  const numbers = facts(body.numbers);
  let context = personal ? fittedFacts(body.context) : facts(body.context);
  if (!numbers || !context) return null;
  if (JSON.stringify({ numbers, context }).length > MOST_CONTEXT) {
    if (!personal) return null;
    context = { [LEFT_OUT]: ["*"] };
  }

  const list = body.attachments ?? [];
  if (!Array.isArray(list) || list.length > Object.keys(ATTACHMENTS).length) return null;
  const blobs = [];
  for (const a of list) {
    const rule = ATTACHMENTS[a?.name];
    if (!rule || !rule.types.includes(a.type) || blobs.some((b) => b.name === a.name)) return null;
    const bytes = base64Bytes(a.data);
    if (!bytes || bytes.length === 0 || bytes.length > rule.most) return null;
    blobs.push({ name: a.name, type: a.type, bytes });
  }
  if (kind === "rating" && (blobs.length || note)) return null;

  return {
    row: { id, kind, detector, signature, rating, platform, channel, variant, version, os, device, page, note,
           numbers: JSON.stringify(numbers), context: JSON.stringify(context),
           attachments: JSON.stringify(blobs.map((b) => ({ name: b.name, type: b.type, size: b.bytes.length }))) },
    blobs,
  };
}

export const blobKey = (id,name,generation) => generation ? `reports/${id}/${generation}/${name}` : `reports/${id}/${name}`;

async function sha256(bytes) {
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

export async function keepReport(deps, parsed, now) {
  const { db, blobs } = deps;
  const { row } = parsed;
  if (await db.first("SELECT 1 AS x FROM problem_reports WHERE id = ?", row.id)) return 204;
  const encoder = new TextEncoder();
  const text = encoder.encode(row.context).byteLength + encoder.encode(row.numbers).byteLength + (row.note ? encoder.encode(row.note).byteLength : 0);
  const bytes = parsed.blobs.reduce((sum, b) => sum + b.bytes.length, 0) + text;
  const hashes = await Promise.all(parsed.blobs.map(b => sha256(b.bytes)));
  const signature = await sha256(encoder.encode(JSON.stringify([row,hashes])));
  let pending = await db.first("SELECT signature,generation,at FROM pending_reports WHERE id=?",row.id);
  if (!pending) {
    const generation = crypto.randomUUID();
    const shareKind = row.kind === "problem" ? "problem_report" : "report";
    const share = parsed.address === undefined ? null : await shareStatement(deps, shareKind, parsed.address, 1, bytes);
    if (parsed.address !== undefined && !share) return 429;
    try {
      await db.batch([admission("report",now,1,bytes,text,MOST_PER_DAY,MOST_BYTES_PER_DAY,MOST_ROW_TEXT_PER_DAY),
        {sql:"INSERT INTO pending_reports(id,signature,generation,at,bytes,text_bytes,attachments) VALUES (?,?,?,?,?,?,?)",
          params:[row.id,signature,generation,now,bytes,text,row.attachments]},...(share ? [share] : [])]);
      pending = {signature,generation,at:now};
    } catch (error) {
      if (await db.first("SELECT 1 FROM problem_reports WHERE id=?",row.id)) return 204;
      pending = await db.first("SELECT signature,generation,at FROM pending_reports WHERE id=?",row.id);
      if (!pending) { if (quotaError(error)) return 429; throw error; }
    }
  }
  if (pending.signature !== signature) return 409;
  const keys = parsed.blobs.map(b => blobKey(row.id,b.name,pending.generation));
  for (const [i,b] of parsed.blobs.entries()) {
    if (!(await blobs.put(keys[i], b.bytes, {sha256:hashes[i]}))) return 500;
  }
  const result = await db.batch([
    {sql:`INSERT OR IGNORE INTO problem_reports(id,received_at,kind,detector,signature,rating,platform,channel,variant,
       version,os,device,page,note,numbers,context,attachments,bytes,object_generation)
       SELECT ?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,? WHERE EXISTS (SELECT 1 FROM pending_reports WHERE id=? AND generation=?)`,
     params:[row.id,pending.at,row.kind,row.detector,row.signature,row.rating,row.platform,row.channel,row.variant,
       row.version,row.os,row.device,row.page,row.note,row.numbers,row.context,row.attachments,bytes,pending.generation,row.id,pending.generation]},
    {sql:"DELETE FROM pending_reports WHERE id=? AND generation=?",params:[row.id,pending.generation]}]);
  if (!result[0].changes) {
    const complete = await db.first("SELECT object_generation FROM problem_reports WHERE id=?",row.id);
    if (complete?.object_generation !== pending.generation) {
      for (const key of keys) await db.run("INSERT OR IGNORE INTO report_object_trash VALUES (?)",key);
      return complete ? 204 : 503;
    }
  }
  return 204;
}

export async function forgetOldReports(deps, now) {
  await deps.db.run("DELETE FROM pending_reports WHERE id IN (SELECT id FROM pending_reports WHERE at<? ORDER BY at LIMIT 200)", now - 86_400_000);
  const trash = (await deps.db.all("SELECT object_key FROM report_object_trash ORDER BY object_key LIMIT 200")).map((r) => r.object_key);
  if (trash.length) {
    await deleteBlobs(deps.blobs, trash);
    await deps.db.run("DELETE FROM report_object_trash WHERE object_key IN (SELECT value FROM json_each(?))", JSON.stringify(trash));
  }
  const old = await deps.db.all("SELECT id, attachments, object_generation FROM problem_reports WHERE received_at < ? LIMIT 200", now - KEEP);
  if (old.length) {
    const keys = [];
    for (const r of old) {
      let names = [];
      try { names = JSON.parse(r.attachments).map((a) => a.name); } catch { names = []; }
      for (const name of names) keys.push(blobKey(r.id, name, r.object_generation));
    }
    await deleteBlobs(deps.blobs, keys);
    await deps.db.run(
      "DELETE FROM problem_reports WHERE id IN (SELECT value FROM json_each(?))",
      JSON.stringify(old.map((r) => r.id)),
    );
  }
  return old.length;
}

export function reportRoutes(app, deps, { readJson, TOO_LARGE, BAD, clientIp }) {
  app.post("/v1/reports", async (c) => {
    if (!(await deps.limit("api", clientIp(c)))) return c.body(null, 429);
    const body = await readJson(c, MOST_BODY);
    if (body === TOO_LARGE) return c.body(null, 413);
    const parsed = body === BAD ? null : parseReport(body);
    if (!parsed) return c.body(null, 400);
    return c.body(null, await keepReport(deps, { ...parsed, address: clientIp(c) }, deps.now()));
  });
}
