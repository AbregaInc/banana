import * as box from "./mail-mailbox.js";
import { mailReadUnits, reserveMailRead, nextMailReadAt, MAIL_READ_UNITS_PER_MINUTE } from "./mail-read-pacing.js";
import { mailLink } from "./mail-grant.js";
import { featureAllowed, googleCapabilities } from "./feature-access.js";
import { GoogleRefused } from "./google.js";
import { sha256Hex, hex } from "./crypto.js";
import { pushTo } from "./push.js";
import { snoozeAssertions } from "./mail-snooze.js";
import { buildMailClearPayload, consumeClearedAlerts, planMailAlert } from "./mail-alerts.js";
import { senderAddress, senderKey, hasBlockedSenders, matchingSenderPolicy, senderRuleWasApplied, recordSenderRuleApplied, senderPolicy, setSenderPolicy } from "./sender-policy.js";
import { runPool, clampConcurrency, MAX_GOOGLE_CONCURRENCY, DEFAULT_GOOGLE_CONCURRENCY } from "./pool.js";

const SECOND = 1000, MINUTE = 60 * SECOND, DAY = 24 * 60 * MINUTE;
export const CACHE_MOST = 8 * 1024 * 1024;
const ACTIVE = 2 * MINUTE;
const FRESH_POLL_GAP = 2 * SECOND;
const POLL_ACTIVE = 10 * SECOND, POLL_RECENT = 2 * MINUTE, POLL_IDLE = 30 * MINUTE;
const LABEL_CHECK_EVERY = 10 * MINUTE;
const STEPS_PER_ALARM = 25;
const BACKOFF = MINUTE;
const POLL_ACTIVE_WATCHED = MINUTE, POLL_RECENT_WATCHED = 10 * MINUTE, POLL_IDLE_WATCHED = 2 * 60 * MINUTE;
export const WATCH_RENEW_BEFORE = DAY;
export const FILL_CEILING_UNITS_PER_MINUTE = MAIL_READ_UNITS_PER_MINUTE;
export const FILL_RESERVE_UNITS = 60;
export const FILL_UNITS_PER_SECOND = (FILL_CEILING_UNITS_PER_MINUTE - FILL_RESERVE_UNITS) / 60;
const FILL_READ_UNITS = 60;
export const FILL_BACKOFF = 5 * MINUTE;
export const FILL_RAMP = 5 * MINUTE;
const FILL_FLOOR = 0.125;
const FILL_OLD_STOP = 20;
const FILL_AGAIN = 6 * 60 * MINUTE;
export const PUSH_GAP = 3 * MINUTE;
export const ALERT_SILENT_COOLDOWN = 2 * MINUTE;
export const MAIL_PUSH = { aps: { "content-available": 1 }, b: { k: "mail" } };
const SNOOZE_THREADS = 5;
const SENDER_BACKFILL_BATCH = 50;
export const FETCH_CONCURRENCY = 4;
export const SENDER_BACKFILL_CONCURRENCY = 8;
export const R2_CONCURRENCY = 8;
export const ALERT_CLEAR_CONCURRENCY = 6;

class Retry extends Error { constructor(at) { super("retry"); this.at = at; } }
class Paced extends Retry {}
class Unauthorized extends Error {}

const encoder = new TextEncoder(), decoder = new TextDecoder();
const notFound = (body) => body?.error?.code === 404 && (body.error.status === "NOT_FOUND" || body.error.errors?.some((e) => e?.reason === "notFound"));

async function answerBytes(answer, cap) {
  if (answer.body !== undefined || !answer.stream) {
    const bytes = encoder.encode(JSON.stringify(answer.body ?? null));
    return bytes.length > cap ? { tooLarge: true } : { bytes };
  }
  const reader = answer.stream.getReader();
  const chunks = [];
  let size = 0;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > cap) { await reader.cancel().catch(() => {}); return { tooLarge: true }; }
      chunks.push(value);
    }
  } finally { reader.releaseLock(); }
  const bytes = new Uint8Array(size);
  let offset = 0;
  for (const c of chunks) { bytes.set(c, offset); offset += c.byteLength; }
  return { bytes };
}
const parse = (bytes) => { try { return JSON.parse(decoder.decode(bytes)); } catch { return undefined; } };

export async function contentKey(sub, id, attachmentID = null) {
  const base = `mail/${await sha256Hex(sub)}/${await sha256Hex(id)}`;
  return attachmentID ? `${base}/a-${await sha256Hex(attachmentID)}` : `${base}/m`;
}
export const contentAAD = (sub, id, attachmentID = null) => `mail-content:${sub}:${id}${attachmentID ? `:${attachmentID}` : ""}`;

const TEXT_MEDIA = {
  pdf: "application/pdf",
  docx: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
  xlsx: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
  xlsm: "application/vnd.ms-excel.sheet.macroenabled.12",
  xlsb: "application/vnd.ms-excel.sheet.binary.macroenabled.12",
  xls: "application/vnd.ms-excel",
  ods: "application/vnd.oasis.opendocument.spreadsheet",
  odt: "application/vnd.oasis.opendocument.text",
  numbers: "application/vnd.apple.numbers",
};
const TEXT_CONVERTED = new Set(Object.keys(TEXT_MEDIA));
const TEXT_PLAIN = new Set(["txt", "csv", "ics", "md", "tsv", "json", "xml", "html", "htm"]);
export const TEXT_FILE_MOST = CACHE_MOST;
export const TEXT_PART_CHARS = 50_000;
export const TEXT_MESSAGE_CHARS = 200_000;
export const TEXT_KEY = "banana-attachment-text-v1";
const TEXT_TRIES = 3;
const extension = (name) => (/\.([a-z0-9]{1,8})$/i.exec(name ?? "")?.[1] ?? "").toLowerCase();

export function textParts(payload) {
  const out = [];
  const walk = (part) => {
    if (!part) return;
    const ext = extension(part.filename);
    const size = Number(part.body?.size ?? 0);
    if (part.filename && (TEXT_CONVERTED.has(ext) || TEXT_PLAIN.has(ext)) && size <= TEXT_FILE_MOST
        && (part.body?.attachmentId || part.body?.data)) {
      out.push({ partId: part.partId ?? "", name: part.filename, ext, attachmentId: part.body.attachmentId ?? null, data: part.body.attachmentId ? null : part.body.data ?? null });
    }
    for (const child of part.parts ?? []) walk(child);
  };
  walk(payload);
  return out;
}
const fromBase64url = (value) => {
  const s = value.replace(/-/g, "+").replace(/_/g, "/");
  const bin = atob(s + "===".slice((s.length + 3) % 4));
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  return bytes;
};
const tidy = (text) => text.replace(/[ \t]+/g, " ").replace(/\n{3,}/g, "\n\n").trim();

export function createMailbox({ port, deps, vault, blobs, alarm, destroy }) {
  let policyBusy = null;
  let syncBusy = null;
  let maintenanceBusy = null;
  let urgentFeeds = 0;
  let wipeGeneration = 0;
  const inflight = new Map();
  const policyInflight = new Map();
  let ready = false;
  const now = () => deps.now();
  let walk = { opened: 0, openMS: 0, reads: 0, readMS: 0, converted: 0, convertMS: 0, waits: 0, stored: 0, empty: 0, errors: {} };
  const noteError = (kind) => { walk.errors[kind] = (walk.errors[kind] ?? 0) + 1; };
  const setup = () => { if (!ready) { box.migrate(port); ready = true; } };

  async function syncLock(work, { wait = true } = {}) {
    while (syncBusy) { if (!wait) return undefined; await syncBusy.catch(() => {}); }
    const run = (async () => work())();
    syncBusy = run;
    try { return await run; } finally { if (syncBusy === run) syncBusy = null; }
  }

  async function maintenanceLock(work, { wait = true } = {}) {
    while (maintenanceBusy) { if (!wait) return undefined; await maintenanceBusy.catch(() => {}); }
    const run = (async () => work())();
    maintenanceBusy = run;
    try { return await run; } finally { if (maintenanceBusy === run) maintenanceBusy = null; }
  }

  async function policyLock(work) {
    while (policyBusy) await policyBusy.catch(() => {});
    const run = (async () => work())();
    policyBusy = run;
    try { return await run; } finally { if (policyBusy === run) policyBusy = null; }
  }

  async function access() {
    const who = box.identity(port);
    if (!who.sub || !who.account) return null;
    if (!(await featureAllowed(deps, who.account, "email"))) return null;
    const link = await mailLink(deps, who.account, who.email);
    const can = link && googleCapabilities({ ...link, has_token: Boolean(link.refresh_token) });
    if (!link || link.sub !== who.sub || !can.mailModify) return null;
    try {
      const { accessToken } = await deps.google.refresh(await vault.open(link.sub, link.refresh_token));
      return { token: accessToken, sub: link.sub, email: who.email, account: who.account, modify: can.mailModify };
    } catch (error) {
      if (error instanceof GoogleRefused) return null;
      throw new Retry(now() + BACKOFF);
    }
  }

  async function gmail(who, request, { background = false, maxWait = background ? 0 : 10_000 } = {}) {
    const reservation = await reserveMailRead(deps, who.sub, request, { maxWait });
    if (!reservation) throw new Paced(await nextMailReadAt(deps, who.sub));
    if (reservation.waitMS > 0) await deps.sleep(reservation.waitMS);
    let answer;
    try { answer = await deps.google.mailRead(who.token, request); }
    catch (error) { console.log(`mailbox: gmail read failed (${error.name})`); throw new Retry(now() + BACKOFF); }
    if ([401, 403].includes(answer.status)) {
      const { bytes } = await answerBytes(answer, 64 * 1024);
      refused(answer.status, bytes && parse(bytes));
    }
    if (answer.status === 429) { noteLimited(); throw new Retry(now() + BACKOFF); }
    if (answer.status >= 500) throw new Retry(now() + BACKOFF);
    return answer;
  }
  function fillFactor(at = now()) {
    const limited = box.getMeta(port, "fill_limited_at");
    if (limited === null) return 1;
    const base = Number(box.getMeta(port, "fill_factor") ?? 1), t = at - Number(limited);
    if (t < FILL_BACKOFF) return base;
    if (t < FILL_BACKOFF + FILL_RAMP) return base + (1 - base) * (t - FILL_BACKOFF) / FILL_RAMP;
    return 1;
  }
  function noteLimited() {
    box.setMeta(port, "fill_factor", Math.max(FILL_FLOOR, fillFactor() / 2));
    box.setMeta(port, "fill_limited_at", now());
  }
  async function gmailJSON(who, request, options) {
    const answer = await gmail(who, request, options);
    const { bytes, tooLarge } = await answerBytes(answer, 8 * 1024 * 1024);
    if (tooLarge) throw new Retry(now() + BACKOFF);
    return { status: answer.status, body: parse(bytes) };
  }
  function refused(status, body) {
    const reasons = body?.error?.errors?.map((e) => e?.reason) ?? [];
    if (status === 401 || reasons.some((r) => ["insufficientPermissions", "authError"].includes(r))) throw new Unauthorized();
    if (reasons.some((r) => ["rateLimitExceeded", "userRateLimitExceeded"].includes(r))) noteLimited();
    throw new Retry(now() + BACKOFF);
  }
  async function pace(who, resource, { background = false, maxWait = background ? 0 : 10_000 } = {}) {
    const reservation = await reserveMailRead(deps, who.sub, { resource, query: [] }, { maxWait });
    if (!reservation) throw new Paced(await nextMailReadAt(deps, who.sub));
    if (reservation.waitMS > 0) await deps.sleep(reservation.waitMS);
  }
  const q = (pairs) => Object.entries(pairs).filter(([, v]) => v !== null && v !== undefined).map(([name, value]) => ({ name, value: String(value) }));

  async function dropContent(ids) {
    if (!ids.length) return;
    const who = box.identity(port);
    const keys = [];
    await runPool([...new Set(ids)], R2_CONCURRENCY, async (id) => {
      const prefix = (await contentKey(who.sub, id)).slice(0, -1);
      keys.push(...await blobs.list(prefix, 1000));
    });
    await runPool(keys, R2_CONCURRENCY, (key) => blobs.delete(key));
  }

  const alarmPace = () => ({ maxWait: urgentFeeds > 0 ? 0 : SECOND });

  async function handshake(who, options = {}) {
    const profile = await gmailJSON(who, { resource: "profile", query: [] }, options);
    if (profile.status !== 200) throw new Retry(now() + BACKOFF);
    if (String(profile.body?.emailAddress ?? "").toLowerCase() !== who.email) throw new Unauthorized();
    const historyId = Number(profile.body.historyId);
    if (!Number.isFinite(historyId) || historyId <= 0) throw new Retry(now() + BACKOFF);
    const labels = await gmailJSON(who, { resource: "labels", query: [] }, options);
    if (labels.status !== 200 || !Array.isArray(labels.body?.labels)) throw new Retry(now() + BACKOFF);
    box.begin(port, { historyId, labels: labels.body.labels.map((l) => l?.id).filter((id) => typeof id === "string" && id), now: now() });
    box.replaceLabels(port, labels.body.labels);
  }

  async function refreshLabels(who, options = {}) {
    const labels = await gmailJSON(who, { resource: "labels", query: [] }, options);
    if (labels.status !== 200 || !Array.isArray(labels.body?.labels)) throw new Retry(now() + BACKOFF);
    box.replaceLabels(port, labels.body.labels);
  }

  async function ensureLabel(who, name, options = {}) {
    await pace(who, "createLabel", options);
    let answer;
    try { answer = await deps.google.mailCreateLabel(who.token, { name, labelListVisibility: "labelHide", messageListVisibility: "hide" }); }
    catch { throw new Retry(now() + BACKOFF); }
    if (answer.status === 200 && typeof answer.body?.id === "string") return box.noteLabel(port, answer.body);
    if (answer.status === 409) return refreshLabels(who, options);
    if ([401, 403].includes(answer.status)) refused(answer.status, answer.body);
    throw new Retry(now() + BACKOFF);
  }

  async function modify(who, change, options = {}) {
    await pace(who, "modify", options);
    let answer;
    try { answer = await deps.google.mailMutation(who.token, { id: change.id, action: "modify", add: change.add, remove: change.remove }); }
    catch { throw new Retry(now() + BACKOFF); }
    if (answer.status === 200) return true;
    if ([401, 403].includes(answer.status)) refused(answer.status, answer.body);
    if (answer.status === 404) return false;
    if (answer.status === 400) box.setMeta(port, "labels_due", 1);
    throw new Retry(now() + BACKOFF);
  }

  async function settleThread(who, thread, options = {}) {
    const floor = box.checkpoint(port);
    const answer = await gmailJSON(who, { resource: "thread", id: thread, query: q({ format: "minimal" }) }, options);
    if (answer.status === 404 && notFound(answer.body)) { box.noteAction(port, box.threadMessages(port, thread), now()); return false; }
    if (answer.status !== 200 || !Array.isArray(answer.body?.messages)) throw new Retry(now() + BACKOFF);
    const messages = answer.body.messages.filter((m) => typeof m?.id === "string" && m.threadId === thread);
    for (const m of messages) box.applyRead(port, m, { floor, now: now() });
    const facts = messages.map((m) => ({ id: m.id, labels: m.labelIds ?? [], internalDate: m.internalDate }));
    let result = snoozeAssertions(facts, box.labelNames(port), now());
    if (result.missing) {
      await ensureLabel(who, result.missing, options);
      result = snoozeAssertions(facts, box.labelNames(port), now());
      if (result.missing) throw new Retry(now() + BACKOFF);
    }
    const changed = [];
    try {
      for (const change of result.changes) if (await modify(who, change, options)) changed.push(change.id);
    } finally {
      if (changed.length) box.noteAction(port, changed, now());
    }
    return result.rule === "wake" && changed[0] === result.changes[0]?.id;
  }

  async function snoozeStep(who, options = {}) {
    const due = box.snoozeDue(port, { now: now(), limit: SNOOZE_THREADS });
    if (!due.length) return false;
    if (!who.modify) {
      for (const thread of due) box.snoozeSettled(port, thread, now());
      return false;
    }
    let woke = false;
    try {
      for (const thread of due) {
        let paced = false;
        try { if (await settleThread(who, thread, options)) woke = true; }
        catch (error) { if (error instanceof Paced) paced = true; throw error; }
        finally { if (!paced) box.snoozeSettled(port, thread, now()); }
      }
    } finally {
      if (woke) box.setMeta(port, "push_due", now());
    }
    return true;
  }

  async function poll(who, { pages = 5, push = false, maxWait } = {}) {
    const start = box.checkpoint(port);
    let token = null;
    let changed = 0;
    const paceOptions = maxWait === undefined ? {} : { maxWait };
    for (let i = 0; i < pages; i++) {
      const answer = await gmailJSON(who, { resource: "history", query: q({ startHistoryId: start, maxResults: 500, pageToken: token }) }, paceOptions);
      if (answer.status === 404 && notFound(answer.body)) { box.expire(port); return; }
      if (answer.status !== 200 || !answer.body) throw new Retry(now() + BACKOFF);
      const applied = box.applyHistory(port, answer.body, { start: box.checkpoint(port), now: now() });
      changed += applied.changed ?? 0;
      if (applied.dropContent.length) await dropContent(applied.dropContent);
      token = answer.body.nextPageToken ?? null;
      if (!token) break;
    }
    box.setMeta(port, "poll", null);
    if (push && changed > 0) box.setMeta(port, "push_due", now());
    await flushClearedMailAlerts();
  }

  async function verifyBatch(who, { prio = null, limit = 10, maxWait } = {}) {
    const next = box.verifyNext(port, { limit, prio });
    const checkSenders = who.modify && hasBlockedSenders(port);
    const readInterval = Math.ceil(mailReadUnits({ resource: "message", query: q({ format: "minimal" }) }) * 60_000 / MAIL_READ_UNITS_PER_MINUTE);
    const available = maxWait === undefined ? MAX_GOOGLE_CONCURRENCY : Math.max(1, Math.floor(maxWait / readInterval));
    const concurrency = clampConcurrency(deps.config?.mailVerifyConcurrency, DEFAULT_GOOGLE_CONCURRENCY, Math.min(available, MAX_GOOGLE_CONCURRENCY));
    let processed = 0;
    try {
      await runPool(next, concurrency, async ({ id }) => {
        if (urgentFeeds > 0) return;
        const workerPace = maxWait === undefined ? {} : { maxWait };
        const floor = box.checkpoint(port);
        const answer = await gmailJSON(who, { resource: "message", id,
          query: q({ format: checkSenders ? "metadata" : "minimal", ...(checkSenders ? { metadataHeaders: "From" } : {}) }) }, workerPace);
        if (answer.status === 200 && answer.body?.id === id) {
          const value = await enforceSenderPolicy(who, answer.body, workerPace);
          if (!box.applyRead(port, value, { floor, now: now() }).gone) await noteFrom(answer.body);
        }
        else if (answer.status === 404 && notFound(answer.body)) {
          if (box.applyGone(port, id, { now: now() }).cached) await dropContent([id]);
        } else if (answer.status === 400) box.verifyDone(port, id);
        else throw new Retry(now() + BACKOFF);
        processed++;
      });
    } finally {
      if (processed > 0) await flushClearedMailAlerts();
    }
    return next.length > 0;
  }

  async function noteFrom(message) {
    const from = message?.payload?.headers?.find((h) => String(h?.name).toLowerCase() === "from");
    const address = senderAddress(from?.value);
    if (address) box.noteSender(port, await sha256Hex(address), now());
  }

  async function senderBackfill(who) {
    const state = box.getMeta(port, "sender_backfill");
    if (state === "done") return false;
    const rows = box.senderBackfillNext(port, { after: Number(state ?? 0), limit: SENDER_BACKFILL_BATCH });
    await runPool(rows, SENDER_BACKFILL_CONCURRENCY, async (r) => {
      await noteFrom(await storedMessage(who, r.id));
    });
    box.setMeta(port, "sender_backfill", rows.length < SENDER_BACKFILL_BATCH ? "done" : rows.at(-1).r);
    return rows.length > 0;
  }

  async function messagePolicyKeys(message) {
    const keys = new Set();
    const from = (message.payload?.headers ?? []).filter((h) => h.name?.toLowerCase() === "from");
    if (from.length !== 1) return keys;
    const address = senderAddress(from[0].value);
    if (!address) return keys;
    const host = address.slice(address.lastIndexOf("@") + 1);
    let domain = null;
    try { domain = new URL(`https://${host}`).hostname.toLowerCase(); } catch {}
    const [addrKey, domainKey] = await Promise.all([senderKey(address), domain ? senderKey(domain, "domain") : null]);
    keys.add(addrKey);
    if (domainKey) keys.add(domainKey);
    return keys;
  }

  async function enforceSenderPolicy(who, message, { maxWait = 10_000 } = {}) {
    if (!who.modify || !ready || !hasBlockedSenders(port)) return message;
    const rule = await matchingSenderPolicy(port, message, who.email);
    if (!rule) return message;
    if (message.labelIds.includes("SPAM")) {
      await policyLock(() => { if (ready) recordSenderRuleApplied(port, message.id, rule.period); });
      return message;
    }
    if (!message.labelIds.includes("INBOX")) return message;
    const keys = await messagePolicyKeys(message);
    for (;;) {
      const existing = policyInflight.get(message.id);
      if (existing) {
        try {
          const updated = await existing.promise;
          return updated ? { ...message, labelIds: updated.labelIds, historyId: updated.historyId } : message;
        } catch (error) {
          if (error instanceof Retry && maxWait > existing.maxWait) continue;
          throw error;
        }
      }
      const entry = { maxWait, keys, promise: null };
      entry.promise = (async () => {
        try {
          const check = await policyLock(() => {
            if (!ready || !hasBlockedSenders(port) || senderRuleWasApplied(port, message.id, rule.period)) return null;
            return { gen: wipeGeneration };
          });
          if (!check) return null;
          await modify(who, { id: message.id, add: ["SPAM"], remove: ["INBOX"] }, { maxWait });
          const answer = await gmailJSON(who, { resource: "message", id: message.id, query: q({ format: "minimal" }) }, { maxWait });
          if (answer.status !== 200 || answer.body?.id !== message.id || !answer.body.labelIds?.includes("SPAM")
              || answer.body.labelIds.includes("INBOX")) throw new Retry(now() + BACKOFF);
          await policyLock(() => {
            if (wipeGeneration !== check.gen || !ready) return;
            recordSenderRuleApplied(port, message.id, rule.period);
          });
          return { labelIds: answer.body.labelIds, historyId: answer.body.historyId };
        } finally {
          if (policyInflight.get(message.id) === entry) policyInflight.delete(message.id);
        }
      })();
      policyInflight.set(message.id, entry);
      const updated = await entry.promise;
      return updated ? { ...message, labelIds: updated.labelIds, historyId: updated.historyId } : message;
    }
  }

  async function labelCheck(who, options = {}) {
    await runPool(["INBOX", "UNREAD"], 2, async (label) => {
      const floor = box.checkpoint(port);
      const listed = new Set();
      let token = null, complete = false;
      for (let page = 0; page < 2; page++) {
        const answer = await gmailJSON(who, { resource: "messages", query: q({ labelIds: label, maxResults: 500, pageToken: token }) }, options);
        if (answer.status !== 200) throw new Retry(now() + BACKOFF);
        const ids = Array.isArray(answer.body?.messages) ? answer.body.messages : [];
        for (const m of ids) if (m?.id) listed.add(m.id);
        box.applyListing(port, { label, ids, floor, now: now(), mark: false, verifyOnly: true });
        token = answer.body?.nextPageToken ?? null;
        if (!token) { complete = true; break; }
      }
      if (complete) box.checkLabelAbsence(port, { label, listed, floor, now: now() });
    });
    box.setMeta(port, "label_check_at", now());
    await flushClearedMailAlerts();
  }

  async function scanStep(who, scan) {
    if (scan.phase === "closing") { box.closeBatch(port, { scan, now: now() }); return true; }
    const label = scan.order[scan.index];
    const head = scan.head && label === "INBOX" && scan.token === null;
    const request = { resource: "messages", query: q({ labelIds: label || null, includeSpamTrash: "true", maxResults: head ? 50 : 500, pageToken: scan.token }) };
    let answer;
    try { answer = await gmailJSON(who, request, { background: !head }); }
    catch (error) { if (error instanceof Retry && !head) return false; throw error; }
    if (answer.status === 400 && scan.token) {
      box.setMeta(port, "scan", JSON.stringify({ ...scan, token: null }));
      return true;
    }
    if (answer.status !== 200) throw new Retry(now() + BACKOFF);
    const ids = Array.isArray(answer.body?.messages) ? answer.body.messages : [];
    box.applyListing(port, { label, ids, floor: scan.floor, now: now() });
    if (head) for (const m of ids) if (typeof m?.id === "string") port.exec("INSERT OR IGNORE INTO fetch (id, prio, at) VALUES (?, 0, ?)", m.id, now());
    const token = answer.body?.nextPageToken ?? null;
    const next = { ...scan, head: head ? false : scan.head, token };
    if (!token) { next.index++; next.token = null; }
    if (next.index >= scan.order.length) { next.phase = "closing"; next.after = 0; }
    box.setMeta(port, "scan", JSON.stringify(next));
    return true;
  }

  const watched = () => deps.config.mailPushTopic && Number(box.getMeta(port, "watch_expires") ?? 0) > now();
  function pollEvery() {
    const read = Number(box.getMeta(port, "read_at") ?? 0), w = watched();
    return now() - read < ACTIVE ? (w ? POLL_ACTIVE_WATCHED : POLL_ACTIVE)
      : now() - read < DAY ? (w ? POLL_RECENT_WATCHED : POLL_RECENT) : (w ? POLL_IDLE_WATCHED : POLL_IDLE);
  }
  const pollDue = () => box.getMeta(port, "poll") !== null || now() - Number(box.getMeta(port, "polled_at") ?? 0) >= pollEvery();

  async function syncStep() {
    const who = await access();
    if (!who) return { unauthorized: true };
    const pacing = alarmPace();
    if (box.checkpoint(port) === null) { await handshake(who, pacing); return { next: now() }; }
    if (deps.config.mailPushTopic && Number(box.getMeta(port, "watch_expires") ?? 0) - now() < WATCH_RENEW_BEFORE
        && now() - Number(box.getMeta(port, "watch_tried_at") ?? 0) >= 60 * MINUTE) {
      box.setMeta(port, "watch_tried_at", now());
      try { await watch(who); } catch (error) { if (!(error instanceof Retry)) throw error; }
      return { next: now() };
    }
    if (await verifyBatch(who, { prio: 0, ...pacing })) return { next: now() };
    if (pollDue()) { await poll(who, { push: true, ...pacing }); return { next: now() }; }
    if (box.getMeta(port, "labels_due") !== null) { await refreshLabels(who, pacing); return { next: now() }; }
    if (await snoozeStep(who, pacing)) return { next: now() };
    const fetch = box.fetchNext(port, FETCH_CONCURRENCY);
    if (fetch.length) {
      const concurrency = clampConcurrency(deps.config?.mailFetchConcurrency, 1, FETCH_CONCURRENCY);
      await runPool(fetch, concurrency, async (id) => {
        if (urgentFeeds > 0) return;
        try { await content(who, id, null, alarmPace()); }
        catch (error) {
          if (error instanceof Unauthorized || error instanceof Paced) throw error;
          box.fetchFailed(port, id, now());
          throw error;
        }
        box.fetchDone(port, id);
      });
      return { next: now() };
    }
    const pushAt = await pushIfDue();
    if (box.complete(port) && now() - Number(box.getMeta(port, "label_check_at") ?? 0) >= LABEL_CHECK_EVERY
        && now() - Number(box.getMeta(port, "read_at") ?? 0) < DAY) {
      await refreshLabels(who, pacing);
      await labelCheck(who, pacing);
      return { next: now() };
    }
    if (await verifyBatch(who, pacing)) return { next: now() };
    const scan = box.scanState(port);
    if (scan) return { next: (await scanStep(who, scan)) ? now() : Math.max(now() + 100, await nextMailReadAt(deps, who.sub)) };
    return { maintenance: true, who, pushAt };
  }

  async function maintenanceStep(who, pushAt) {
    if (await senderBackfill(who)) return now();
    const textAt = await textStep(who);
    if (textAt !== null && textAt <= now()) return now();
    const fillAt = await fillStep(who);
    if (fillAt !== null && fillAt <= now()) return now();
    const dropped = box.maintain(port, { now: now(), keepSince: fillSince() ?? 0 });
    if (dropped.length) await dropContent(dropped);
    return Math.min(Number(box.getMeta(port, "polled_at") ?? now()) + pollEvery(), fillAt ?? Infinity, pushAt ?? Infinity, textAt ?? Infinity);
  }

  const fillSince = () => (deps.config.mailFillDays ? now() - deps.config.mailFillDays * DAY : null);

  async function fillStep(who) {
    const state = box.fillState(port);
    const window = deps.config.mailFillDays ?? null;
    const setFill = (next) => box.setFillState(port, { ...next, window });
    const covered = state.window === undefined ? 183 : state.window;
    const wider = covered !== null && (window === null || window > covered);
    if (state.done !== null) {
      if (!wider && now() - state.done < FILL_AGAIN) return state.done + FILL_AGAIN;
      setFill({ after: null, old: 0, done: null });
      return now();
    }
    const nextAt = Number(box.getMeta(port, "fill_next_at") ?? 0);
    if (nextAt > now()) return nextAt;
    const since = fillSince();
    let after = state.after, old = state.old;
    for (let i = 0; i < 50; i++) {
      const [r] = box.fillNext(port, { after, limit: 1 });
      if (!r) { setFill({ after, old, done: now() }); return null; }
      if (!box.fillSkips(r, since)) break;
      after = r.id;
      if (since !== null && r.date !== null && r.date < since && ++old >= FILL_OLD_STOP) { setFill({ after, old, done: now() }); return null; }
    }
    if (after !== state.after) { setFill({ after, old, done: null }); return now(); }
    const [next] = box.fillNext(port, { after, limit: 1 });
    const started = now();
    let answer;
    try { answer = await content(who, next.id, null, { background: true }); }
    catch (error) {
      if (error instanceof Retry) {
        const paced = now() + Math.ceil(FILL_READ_UNITS * 1000 / (FILL_UNITS_PER_SECOND * fillFactor()));
        if (box.getMeta(port, "fill_limited_at") !== null && now() - Number(box.getMeta(port, "fill_limited_at")) < 1000) {
          box.setMeta(port, "fill_next_at", paced);
          return paced;
        }
        return Math.max(now() + 100, await nextMailReadAt(deps, who.sub));
      }
      throw error;
    }
    const date = box.contentState(port, next.id)?.date ?? null;
    old = since !== null && date !== null && date < since ? old + 1 : 0;
    setFill({ after: next.id, old, done: old >= FILL_OLD_STOP ? now() : null });
    box.setMeta(port, "fill_next_at", started + Math.ceil(FILL_READ_UNITS * 1000 / (FILL_UNITS_PER_SECOND * fillFactor())));
    if (answer?.fetched) box.setMeta(port, "filled", Number(box.getMeta(port, "filled") ?? 0) + 1);
    return now();
  }

  async function storedMessage(who, id) {
    const started = Date.now();
    try { return await storedMessageTimed(who, id); } finally { walk.opened++; walk.openMS += Date.now() - started; }
  }
  async function storedMessageTimed(who, id) {
    const object = await blobs.get(await contentKey(who.sub, id));
    if (!object) return null;
    try {
      const plain = await vault.openBytes(contentAAD(who.sub, id), new Uint8Array(await new Response(object.body).arrayBuffer()));
      return JSON.parse(new TextDecoder().decode(plain));
    } catch { return null; }
  }

  async function partText(who, id, part) {
    let bytes;
    if (part.data) bytes = fromBase64url(part.data);
    else {
      const started = Date.now();
      const answer = await gmail(who, { resource: "attachment", id, attachmentID: part.attachmentId, query: [] }, { background: true });
      walk.reads++; walk.readMS += Date.now() - started;
      const { bytes: raw, tooLarge } = await answerBytes(answer, Math.ceil(TEXT_FILE_MOST * 1.4) + 4096);
      if (tooLarge || answer.status !== 200) { noteError(tooLarge ? "read:too-large" : `read:${answer.status}`); return ""; }
      const data = parse(raw)?.data;
      if (typeof data !== "string") return "";
      bytes = fromBase64url(data);
    }
    if (TEXT_PLAIN.has(part.ext)) return tidy(new TextDecoder("utf-8", { fatal: false }).decode(bytes)).slice(0, TEXT_PART_CHARS);
    if (!deps.ai?.toMarkdown) return "";
    const started = Date.now();
    let result;
    try { result = await deps.ai.toMarkdown({ name: part.name, blob: new Blob([bytes], { type: TEXT_MEDIA[part.ext] }) }); }
    catch (error) {
      noteError(`convert-throw:${part.ext}:${error?.name}:${String(error?.message ?? "").slice(0, 60)}`);
      return "";
    }
    walk.converted++; walk.convertMS += Date.now() - started;
    const one = Array.isArray(result) ? result[0] : result;
    if (one?.format === "error") noteError(`convert:${part.ext}:${String(one.error ?? "").slice(0, 60)}`);
    else if (typeof one?.data !== "string") noteError(`convert:${part.ext}:no-data`);
    return one?.format === "error" || typeof one?.data !== "string" ? "" : tidy(one.data).slice(0, TEXT_PART_CHARS);
  }

  async function textStep(who) {
    const nextAt = Number(box.getMeta(port, "text_next_at") ?? 0);
    if (nextAt > now()) return nextAt;
    for (let i = 0; i < 50; i++) {
      const job = box.textNext(port);
      if (!job) return null;
      const parts = job.parts ?? textParts((await storedMessage(who, job.id))?.payload);
      if (!parts.length) { box.textDone(port, job.id, 2); continue; }
      if (job.tries >= TEXT_TRIES) { box.textDone(port, job.id, 3); continue; }
      try {
        let total = parts.reduce((n, p) => n + (p.text?.length ?? 0), 0);
        for (const part of parts) {
          if (part.text !== undefined) continue;
          part.text = total >= TEXT_MESSAGE_CHARS ? "" : (await partText(who, job.id, part)).slice(0, TEXT_MESSAGE_CHARS - total);
          total += part.text.length;
          box.textProgress(port, job.id, parts);
        }
      } catch (error) {
        if (error instanceof Retry) { walk.waits++; return Math.max(now() + 100, await nextMailReadAt(deps, who.sub)); }
        if (error instanceof Unauthorized) throw error;
        noteError(`throw:${error?.name}:${String(error?.message ?? "").slice(0, 60)}`);
        box.textTried(port, job.id);
        return now();
      }
      const found = parts.filter((p) => p.text).map((p) => ({ partId: p.partId, name: p.name, text: p.text }));
      if (!found.length) { walk.empty++; box.textDone(port, job.id, 2); return now(); }
      const state = box.contentState(port, job.id);
      if (!state || state.gone || state.cached === 0) { box.textDone(port, job.id, 2); return now(); }
      const sealed = await vault.sealBytes(contentAAD(who.sub, job.id, TEXT_KEY), encoder.encode(JSON.stringify({ version: 1, parts: found })));
      const sha = hex(new Uint8Array(await crypto.subtle.digest("SHA-256", sealed)));
      const textKey = await contentKey(who.sub, job.id, TEXT_KEY);
      if (!(await blobs.put(textKey, new Blob([sealed]).stream(), { sha256: sha }))) throw new Error("content store refused");
      const after = box.contentState(port, job.id);
      if (!after || after.gone || after.cached === 0) {
        await blobs.delete(textKey);
        box.textDone(port, job.id, 2);
        return now();
      }
      box.textDone(port, job.id, 1, sealed.length);
      walk.stored++;
      return now();
    }
    return now();
  }

  function recentAlertedDevices() {
    const raw = box.getMeta(port, "alerted_devices");
    if (!raw) return {};
    try {
      const parsed = JSON.parse(raw);
      const cutoff = now() - ALERT_SILENT_COOLDOWN;
      const live = {};
      for (const [id, at] of Object.entries(parsed)) {
        if (typeof at === "number" && at > cutoff) live[id] = at;
      }
      return live;
    } catch { return {}; }
  }

  function recordAlertedDevices(deviceIds) {
    if (!Array.isArray(deviceIds) || !deviceIds.length) return;
    const live = recentAlertedDevices();
    const at = now();
    for (const id of deviceIds) live[id] = at;
    box.setMeta(port, "alerted_devices", JSON.stringify(live));
  }

  async function pushIfDue() {
    const due = box.getMeta(port, "push_due");
    if (due === null) return null;
    const gap = Number(deps.config?.mailPushGapMs) > 0 ? Number(deps.config.mailPushGapMs) : PUSH_GAP;
    const last = Number(box.getMeta(port, "pushed_at") ?? 0);
    if (now() - last < gap) return last + gap;
    box.setMeta(port, "push_due", null);
    box.setMeta(port, "pushed_at", now());
    const { account } = box.identity(port);
    if (account && deps.apns) {
      const recentlyAlerted = Object.keys(recentAlertedDevices());
      try {
        await pushTo(deps, account, {
          payload: MAIL_PUSH,
          collapseId: "mail",
          exceptIds: recentlyAlerted.length ? recentlyAlerted : null,
          label: "push(mail)",
          feature: "mail",
        });
      } catch (error) { console.log(`mailbox: push failed (${error.name})`); }
    }
    return null;
  }

  async function maybePushMailAlert(who, message, { isNew, background }) {
    const { account } = box.identity(port);
    if (!account || !deps.apns) return;
    const plan = planMailAlert(port, box, { accountEmail: who.email, message, now: now(), isNewMail: isNew, background });
    if (!plan) return;
    try {
      const delivered = await pushTo(deps, account, {
        payload: plan.payload,
        collapseId: plan.collapseId,
        pushType: "alert",
        priority: 10,
        label: "push(mail-alert)",
        feature: "mailAlerts",
      });
      recordAlertedDevices(delivered);
    } catch (error) { console.log(`mailbox: mail alert push failed (${error.name})`); }
  }

  async function flushClearedMailAlerts() {
    const who = box.identity(port);
    if (!who.account || !who.email || !deps.apns) return;
    const cleared = consumeClearedAlerts(port, box);
    await runPool(cleared, ALERT_CLEAR_CONCURRENCY, async (entry) => {
      try {
        await pushTo(deps, who.account, {
          payload: buildMailClearPayload({ accountEmail: who.email, threadId: entry.thread, messageId: entry.id }),
          collapseId: `mail-clear:${entry.id}`,
          label: "push(mail-clear)",
          feature: "mailAlerts",
        });
      } catch (error) { console.log(`mailbox: mail clear push failed (${error.name})`); }
    });
  }

  async function watch(who) {
    const topic = deps.config.mailPushTopic;
    if (!topic || !deps.google.mailWatch) return null;
    let answer;
    try { answer = await deps.google.mailWatch(who.token, { topicName: topic }); }
    catch (error) {
      console.log(`mailbox: watch failed (${error.status ?? error.name})`);
      throw new Retry(now() + BACKOFF);
    }
    const expires = Number(answer?.expiration);
    if (!Number.isFinite(expires) || expires <= now()) throw new Retry(now() + BACKOFF);
    box.setMeta(port, "watch_expires", expires);
    await deps.db.run("UPDATE mail_mailboxes SET watch_expires_at = ? WHERE google_sub = ?", expires, who.sub);
    return expires;
  }

  async function run({ steps = STEPS_PER_ALARM } = {}) {
    setup();
    if (!box.identity(port).sub) return null;
    const gen = wipeGeneration;
    let next = now();
    for (let i = 0; i < steps && next !== null && next <= now(); i++) {
      if (urgentFeeds > 0 && i > 0) break;
      let sync;
      try {
        sync = await syncLock(async () => {
          if (wipeGeneration !== gen || !ready || !box.identity(port).sub) return { done: true };
          return syncStep();
        });
      } catch (error) {
        if (error instanceof Unauthorized) { await wipe(); return null; }
        next = error instanceof Paced ? Math.max(error.at, now() + 100)
          : error instanceof Retry ? Math.max(error.at, now() + SECOND) : now() + BACKOFF;
        if (!(error instanceof Retry)) console.log(`mailbox: step failed (${error.name})`);
        break;
      }
      if (sync.done) return null;
      if (sync.unauthorized) { await wipe(); return null; }
      if (!sync.maintenance) { next = sync.next; continue; }
      if (urgentFeeds > 0) break;
      try {
        const result = await maintenanceLock(async () => {
          if (wipeGeneration !== gen || !ready || !box.identity(port).sub) return { done: true };
          return { next: await maintenanceStep(sync.who, sync.pushAt) };
        }, { wait: false });
        if (!result) break;
        if (result.done) return null;
        next = result.next;
      } catch (error) {
        if (error instanceof Unauthorized) { await wipe(); return null; }
        next = error instanceof Paced ? Math.max(error.at, now() + 100)
          : error instanceof Retry ? Math.max(error.at, now() + SECOND) : now() + BACKOFF;
        if (!(error instanceof Retry)) console.log(`mailbox: step failed (${error.name})`);
        break;
      }
    }
    if (wipeGeneration !== gen || !ready || !box.identity(port).sub) return null;
    if (next === null) return null;
    const pushAt = await pushIfDue();
    if (pushAt !== null) next = Math.min(next, pushAt);
    progressLine();
    const wake = box.snoozeNext(port, { now: now() });
    const nextAt = wake !== null && (next <= now() || wake > now()) ? Math.min(next, wake) : next;
    await alarm.set(Math.max(nextAt, now()));
    await recordWake(wake);
    return next;
  }

  function progressLine() {
    if (now() - Number(box.getMeta(port, "progress_logged_at") ?? 0) < MINUTE) return;
    box.setMeta(port, "progress_logged_at", now());
    const st = box.status(port);
    const c = st.counts;
    const states = Object.fromEntries(port.exec("SELECT state, COUNT(*) AS n FROM text GROUP BY state").map((r) => [`text${r.state}`, Number(r.n)]));
    console.log(`mailbox: progress ${JSON.stringify({ messages: c.messages, cached: c.cached, scan: st.scanning, fillDone: st.fill?.done !== null,
      verify: c.verify, fetch: c.fetch, textTodo: c.textTodo, ...states, ...walk })}`);
    walk = { opened: 0, openMS: 0, reads: 0, readMS: 0, converted: 0, convertMS: 0, waits: 0, stored: 0, empty: 0, errors: {} };
  }

  async function recordWake(wake) {
    const stored = box.getMeta(port, "wake_at");
    if ((stored === null ? null : Number(stored)) === wake) return;
    try {
      await deps.db.run("UPDATE mail_mailboxes SET wake_at = ? WHERE google_sub = ?", wake, box.identity(port).sub);
      box.setMeta(port, "wake_at", wake);
    } catch (error) { console.log(`mailbox: wake record failed (${error.name})`); }
  }

  async function content(who, id, attachmentID = null, { background = false, maxWait = background ? 0 : 10_000 } = {}) {
    const gen = wipeGeneration;
    const key = await contentKey(who.sub, id, attachmentID);
    const state = box.contentState(port, id);
    if (state?.gone) return { status: 404, body: { error: { code: 404, status: "NOT_FOUND", message: "Not Found" } } };
    if (state?.cached && await blobs.head(key)) {
      box.touch(port, id, now());
      return { key, aad: contentAAD(who.sub, id, attachmentID), ...box.contentState(port, id) };
    }
    if (inflight.has(key)) return inflight.get(key);
    const work = (async () => {
      const request = attachmentID ? { resource: "attachment", id, attachmentID, query: [] } : { resource: "message", id, query: q({ format: "full" }) };
      const floor = box.checkpoint(port) ?? 0;
      const answer = await gmail(who, request, { background, maxWait });
      const { bytes, tooLarge } = await answerBytes(answer, CACHE_MOST);
      if (tooLarge) return { passthrough: true };
      const body = parse(bytes);
      if (answer.status === 404 && !attachmentID && notFound(body)) {
        if (box.applyGone(port, id, { now: now() }).cached) await dropContent([id]);
        await flushClearedMailAlerts();
        return { status: 404, body };
      }
      if (answer.status !== 200 || body === undefined || (!attachmentID && body?.id !== id)) return { status: answer.status === 200 ? 502 : answer.status, body: body ?? { error: { code: 502, message: "Email temporarily unavailable." } } };
      let inspectedMessage = null;
      if (!attachmentID) {
        const value = await enforceSenderPolicy(who, body, { maxWait: maxWait === 0 ? 1000 : maxWait });
        if (wipeGeneration !== gen || !ready) throw new Unauthorized();
        const read = box.applyRead(port, value, { floor, now: now() });
        if (read.gone) {
          await flushClearedMailAlerts();
          return { status: 404, body: { error: { code: 404, status: "NOT_FOUND", message: "Not Found" } } };
        }
        await noteFrom(body);
        inspectedMessage = value;
      } else if (!box.contentState(port, id)) {
        return { passthrough: true, status: 200, body };
      }
      const sealed = await vault.sealBytes(contentAAD(who.sub, id, attachmentID), bytes);
      const sha = hex(new Uint8Array(await crypto.subtle.digest("SHA-256", sealed)));
      if (!(await blobs.put(key, new Blob([sealed]).stream(), { sha256: sha }))) throw new Error("content store refused");
      if (wipeGeneration !== gen || !ready) { await blobs.delete(key); throw new Unauthorized(); }
      const published = box.markCached(port, id, sealed.length, now());
      if (!attachmentID) {
        const parts = textParts(body.payload);
        if (parts.length) box.textQueue(port, id, parts);
        else box.textDone(port, id, 2);
      }
      const isNew = box.isNewMail(port, id);
      if (published && !background && isNew) box.setMeta(port, "push_due", now());
      if (inspectedMessage && published) {
        await maybePushMailAlert(who, inspectedMessage, { isNew, background });
        await flushClearedMailAlerts();
      }
      return { key, aad: contentAAD(who.sub, id, attachmentID), fetched: true, ...box.contentState(port, id) };
    })();
    inflight.set(key, work);
    try { return await work; } finally { inflight.delete(key); }
  }

  async function wipe() {
    return syncLock(() => maintenanceLock(() => policyLock(async () => {
      if (wipeGeneration > 0 && !ready) return;
      setup();
      const who = box.identity(port);
      if (who.sub) {
        const prefix = `mail/${await sha256Hex(who.sub)}/`;
        for (;;) {
          const keys = await blobs.list(prefix, 1000);
          if (!keys.length) break;
          await runPool(keys, R2_CONCURRENCY, (key) => blobs.delete(key));
        }
        await deps.db.run("DELETE FROM mail_mailboxes WHERE google_sub = ?", who.sub);
      }
      box.drop(port);
      ready = false;
      wipeGeneration++;
      await destroy?.();
    })));
  }

  const arm = async (at = now()) => alarm.set(at);

  return {
    async senderPolicy(request) {
      setup();
      if (request.blocked === undefined) return { status: 200, body: senderPolicy(port, request.key) };
      const result = await policyLock(() => setSenderPolicy(port, request.key, request, now()));
      if (request.blocked === false && result.status === 200) {
        const pending = [...policyInflight.values()].filter((e) => e.keys.has(request.key)).map((e) => e.promise.catch(() => {}));
        if (pending.length) await Promise.all(pending);
      }
      return result;
    },
    run,
    wipe,
    async ensure({ sub, email, account }) {
      setup();
      const epoch = hex(deps.random(16));
      const who = box.ensure(port, { sub, email, account, epoch, now: now() });
      await deps.db.run(`INSERT INTO mail_mailboxes (google_sub, account_id, created_at, read_at) VALUES (?, ?, ?, ?)
        ON CONFLICT (google_sub) DO UPDATE SET account_id = excluded.account_id, read_at = excluded.read_at`, sub, account, now(), now());
      return who;
    },
    async feed({ after, era = 0, limit, fresh, head = false }) {
      setup();
      box.setMeta(port, "read_at", now());
      const needsFreshPoll = () => box.checkpoint(port) === null
        || (fresh && (box.getMeta(port, "poll") !== null || now() - Number(box.getMeta(port, "polled_at") ?? 0) >= FRESH_POLL_GAP));
      if (needsFreshPoll()) {
        urgentFeeds++;
        try {
          await syncLock(async () => {
            if (!ready || !box.identity(port).sub || !needsFreshPoll()) return;
            const who = await access();
            if (!who) return;
            try {
              if (box.checkpoint(port) === null) await handshake(who);
              else await poll(who, { pages: 2, push: true });
            } catch (error) { if (!(error instanceof Retry)) throw error; }
          }, { wait: true });
        } finally {
          urgentFeeds--;
        }
      }
      if (!ready || box.checkpoint(port) === null) return { ready: false };
      await arm();
      const most = Math.min(Math.max(1, limit), box.FEED_MAX);
      return { ready: true, ...(head ? box.head(port, { limit: most }) : box.feed(port, { after, era, limit: most })) };
    },
    async check(ids) { setup(); const result = box.check(port, ids, now()); await arm(); return result; },
    async noteAction(ids, labels = []) { setup(); if (!box.identity(port).sub) return; box.noteAction(port, ids, now(), labels); await arm(); },
    async noteLabel(label) { setup(); if (!box.identity(port).sub) return; box.noteLabel(port, label); await arm(); },
    async poke() { setup(); if (!box.identity(port).sub) return; box.setMeta(port, "poll", 1); await arm(); },
    async profile() {
      setup();
      const who = box.identity(port), position = who.sub ? box.checkpoint(port) : null;
      if (position === null) return null;
      const total = Number(port.exec("SELECT COUNT(*) AS n FROM msg WHERE gone = 0")[0].n);
      return { emailAddress: who.email, historyId: String(position), messagesTotal: total };
    },
    async content({ id, attachmentID = null }) {
      setup();
      try {
        const who = await access();
        if (!who) return { status: 403, body: { error: { code: 403, message: "Email access is unavailable." } } };
        return await content(who, id, attachmentID);
      } catch (error) {
        if (error instanceof Retry) return { status: 429, body: { error: { code: 429, message: "Mail reads are queued. Retry shortly." } }, retryAfter: 1 };
        if (error instanceof Unauthorized) return { status: 403, body: { error: { code: 403, message: "Reconnect Email for this Google account." } } };
        throw error;
      }
    },
    async contents(ids) {
      setup();
      const sub = box.getMeta(port, "sub");
      if (!sub) return [];
      const states = box.contentStates(port, ids, now());
      return Promise.all(states.map(async ({ id, state }) => {
        if (state?.gone) return { id, gone: true };
        if (state?.cached > 0) {
          const text = state.textState === 1
            ? { textKey: await contentKey(sub, id, TEXT_KEY), textAAD: contentAAD(sub, id, TEXT_KEY), textBytes: state.textBytes }
            : {};
          return {
            id,
            key: await contentKey(sub, id),
            aad: contentAAD(sub, id),
            bytes: state.cached,
            known: state.known,
            labels: state.labels,
            history: state.history,
            ...text,
          };
        }
        return { id, missing: true };
      }));
    },
    async wake() { setup(); if (!box.identity(port).sub) return false; box.setMeta(port, "poll", 1); box.setMeta(port, "woken_at", now()); await arm(); return true; },
    async watch() {
      setup();
      if (!box.identity(port).sub || !deps.config.mailPushTopic) return null;
      const who = await access();
      if (!who) { await wipe(); return null; }
      try { return await syncLock(() => (!ready || !box.identity(port).sub ? null : watch(who))); }
      catch (error) { if (error instanceof Retry) return null; throw error; }
    },
    async stopWatch() {
      setup();
      if (!box.identity(port).sub || box.getMeta(port, "watch_expires") === null || !deps.google.mailStopWatch) return false;
      try {
        const who = await access();
        if (who) await deps.google.mailStopWatch(who.token);
      } catch (error) { console.log(`mailbox: watch stop failed (${error.name})`); }
      box.setMeta(port, "watch_expires", null);
      return true;
    },
    async lost(id) {
      setup();
      if (Array.isArray(id)) box.uncacheMany(port, id);
      else box.uncache(port, id);
    },
    async status() { setup(); return box.identity(port).sub ? box.status(port) : null; },
    async knownSenders(hashes) {
      setup();
      if (!box.identity(port).sub || !Array.isArray(hashes)) return [];
      return box.seenSenders(port, [...new Set(hashes.filter((h) => typeof h === "string" && /^[0-9a-f]{64}$/.test(h)))].slice(0, 500));
    },
    arm,
  };
}
