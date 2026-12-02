// Ephemeral APNs alert construction & eligibility for incoming mail (Option A).
// Zero email plaintext (sender names, subjects, snippets) is ever persisted to SQLite/D1:
// payloads are built in memory from the Gmail message during content fetch and discarded.
import addressparser from "nodemailer/lib/addressparser/index.js";
import { MUTED } from "./mail-snooze.js";

export const MAIL_ALERT_CATEGORY = "MAIL_INCOMING";
export const MAIL_ALERT_MAX_AGE_MS = 24 * 60 * 60 * 1000;
export const MAIL_ALERT_BURST_WINDOW_MS = 60 * 1000;
export const MAIL_ALERT_BURST_LIMIT = 3;
const MAX_TRACKED_ALERTS = 200;
const META_KEY = "mail_alerts";
const SUPPRESSED_LABELS = new Set(["SENT", "DRAFT", "SPAM", "TRASH"]);

const ENTITIES = {
  amp: "&",
  lt: "<",
  gt: ">",
  quot: "\"",
  apos: "'",
  nbsp: " ",
};

function decodeEntities(text) {
  if (typeof text !== "string" || !text.includes("&")) return text ?? "";
  return text.replace(/&(#x?[0-9a-fA-F]+|[a-zA-Z]+);/g, (full, body) => {
    if (body[0] === "#") {
      const code = body[1]?.toLowerCase() === "x"
        ? Number.parseInt(body.slice(2), 16)
        : Number.parseInt(body.slice(1), 10);
      return Number.isInteger(code) && code > 0 && code <= 0x10ffff
        ? String.fromCodePoint(code)
        : full;
    }
    return ENTITIES[body.toLowerCase()] ?? full;
  });
}

function cleanText(value, maxLength) {
  if (typeof value !== "string") return "";
  const cleaned = value.replace(/[\x00-\x1f\x7f]+/g, " ").replace(/\s+/g, " ").trim();
  if (!cleaned) return "";
  return cleaned.length > maxLength ? `${cleaned.slice(0, maxLength - 1)}\u{2026}` : cleaned;
}

export function parseFromHeader(raw) {
  if (typeof raw !== "string" || !raw.trim() || /[\x00-\x1f\x7f]/.test(raw)) return null;
  const parsed = addressparser(raw);
  if (parsed.length !== 1 || parsed[0]?.group || !parsed[0]?.address) return null;
  const address = parsed[0].address.trim().toLowerCase();
  if (!address.includes("@") || address.lastIndexOf("@") <= 0) return null;
  return { name: cleanText(parsed[0].name ?? "", 80), address };
}

export function headerValue(message, name) {
  const headers = message?.payload?.headers;
  if (!Array.isArray(headers)) return null;
  const target = name.toLowerCase();
  const match = headers.find((h) => typeof h?.name === "string" && h.name.toLowerCase() === target);
  return typeof match?.value === "string" ? match.value : null;
}

export function isAlertableNewMail(message, { ownEmail, now, isNewMail, background, mutedThread = false }) {
  if (!isNewMail || background || mutedThread) return false;
  if (!message?.id || !message?.threadId) return false;
  const labels = Array.isArray(message.labelIds) ? message.labelIds : [];
  if (!labels.includes("INBOX") || !labels.includes("UNREAD")) return false;
  if (labels.some((label) => SUPPRESSED_LABELS.has(label))) return false;

  const received = Number(message.internalDate);
  if (!Number.isFinite(received) || received < now - MAIL_ALERT_MAX_AGE_MS) return false;

  const from = parseFromHeader(headerValue(message, "From"));
  if (from && ownEmail && from.address === ownEmail.toLowerCase()) return false;
  return true;
}

export function buildMailAlertPayload({ accountEmail, threadId, messageId, senderName, senderAddress, subject, snippet }) {
  const title = cleanText(senderName, 80) || cleanText(senderAddress, 80) || "New email";
  const cleanSubject = cleanText(subject, 120);
  const cleanSnippet = cleanText(decodeEntities(snippet), 180);
  const body = cleanSnippet || cleanSubject || "New message";
  const alert = cleanSubject && body !== cleanSubject
    ? { title, subtitle: cleanSubject, body }
    : { title, body };
  return {
    aps: {
      alert,
      sound: "default",
      "thread-id": `mail:${accountEmail}:${threadId}`,
      category: MAIL_ALERT_CATEGORY,
      "mutable-content": 1,
      "content-available": 1,
    },
    b: {
      k: "mail-alert",
      a: accountEmail,
      t: threadId,
      m: messageId,
    },
  };
}

export function buildMailBurstPayload({ accountEmail, count }) {
  return {
    aps: {
      alert: { title: "New mail", body: `${count} new messages` },
      sound: "default",
      "thread-id": `mail:${accountEmail}`,
      category: MAIL_ALERT_CATEGORY,
      "content-available": 1,
    },
    b: {
      k: "mail-alert",
      a: accountEmail,
    },
  };
}

export function buildMailClearPayload({ accountEmail, threadId = null, messageId = null }) {
  return {
    aps: { "content-available": 1 },
    b: {
      k: "mail-clear",
      a: accountEmail,
      ...(threadId ? { t: threadId } : {}),
      ...(messageId ? { m: messageId } : {}),
    },
  };
}

function loadState(port, box) {
  const raw = box.getMeta(port, META_KEY);
  if (!raw) return { recent: [], burst: [], burstCount: 0 };
  try {
    const parsed = JSON.parse(raw);
    return {
      recent: Array.isArray(parsed.recent) ? parsed.recent : [],
      burst: Array.isArray(parsed.burst) ? parsed.burst : [],
      burstCount: Number.isFinite(parsed.burstCount) ? parsed.burstCount : 0,
    };
  } catch {
    return { recent: [], burst: [], burstCount: 0 };
  }
}

function saveState(port, box, state) {
  box.setMeta(port, META_KEY, JSON.stringify({
    recent: state.recent.slice(-MAX_TRACKED_ALERTS),
    burst: state.burst,
    burstCount: state.burstCount,
  }));
}

function isThreadMuted(port, box, threadId) {
  let mutedLabelId = null;
  for (const [id, name] of box.labelNames(port)) {
    if (name === MUTED) {
      mutedLabelId = id;
      break;
    }
  }
  if (!mutedLabelId) return false;
  const rows = port.exec("SELECT labels FROM msg WHERE thread = ? AND gone = 0", threadId);
  for (const row of rows) {
    if (!row.labels) continue;
    try {
      const labels = JSON.parse(row.labels);
      if (Array.isArray(labels) && labels.includes(mutedLabelId)) return true;
    } catch { /* ignore malformed */ }
  }
  return false;
}

/** Evaluates incoming message in memory and returns an APNs alert request if due, else null. */
export function planMailAlert(port, box, { accountEmail, message, now, isNewMail, background }) {
  const mutedThread = isThreadMuted(port, box, message?.threadId);
  if (!isAlertableNewMail(message, { ownEmail: accountEmail, now, isNewMail, background, mutedThread })) {
    return null;
  }
  const state = loadState(port, box);
  if (state.recent.some((entry) => entry.id === message.id)) return null;

  state.recent.push({ id: message.id, thread: message.threadId });
  state.burst = state.burst.filter((ts) => ts >= now - MAIL_ALERT_BURST_WINDOW_MS);
  state.burst.push(now);

  let payload;
  let collapseId;
  if (state.burst.length <= MAIL_ALERT_BURST_LIMIT) {
    state.burstCount = state.burst.length;
    const from = parseFromHeader(headerValue(message, "From"));
    const subject = headerValue(message, "Subject") ?? "";
    payload = buildMailAlertPayload({
      accountEmail,
      threadId: message.threadId,
      messageId: message.id,
      senderName: from?.name ?? "",
      senderAddress: from?.address ?? "",
      subject,
      snippet: message.snippet ?? "",
    });
    collapseId = `mail-alert:${message.id}`;
  } else {
    state.burstCount = Math.max(state.burst.length, state.burstCount + 1);
    payload = buildMailBurstPayload({ accountEmail, count: state.burstCount });
    collapseId = `mail-alert-burst:${accountEmail}`;
  }

  saveState(port, box, state);
  return { payload, collapseId };
}

/** Finds previously alerted message IDs that are now read, archived, trashed, or gone, removes them
 * from tracked alert state, and returns `{ id, thread }` entries for silent `mail-clear` pushes. */
export function consumeClearedAlerts(port, box) {
  const state = loadState(port, box);
  if (!state.recent.length) return [];

  const placeholders = state.recent.map(() => "?").join(",");
  const rows = port.exec(
    `SELECT id, labels, gone FROM msg WHERE id IN (${placeholders})`,
    ...state.recent.map((e) => e.id),
  );
  const byId = new Map(rows.map((r) => [r.id, r]));

  const remaining = [];
  const cleared = [];
  for (const entry of state.recent) {
    const row = byId.get(entry.id);
    if (!row) continue;
    let labels = [];
    try { labels = row.labels ? JSON.parse(row.labels) : []; } catch { labels = []; }
    const stillActive = !row.gone && labels.includes("INBOX") && labels.includes("UNREAD");
    if (stillActive) {
      remaining.push(entry);
    } else {
      cleared.push(entry);
    }
  }

  if (cleared.length || remaining.length !== state.recent.length) {
    saveState(port, box, { ...state, recent: remaining });
  }
  return cleared;
}
