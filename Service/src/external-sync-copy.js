// Verified third-party calendar sync copy provenance and privacy-placeholder policy.
// Mirrors Banana/Model/GoogleEventWindow.swift (ExternalSyncCopy) and CalendarEventTitlePolicy.
const BANANA_MARKERS = new Set(["banana", "banana-beta", "quarters"]);
export const PRIVACY_PLACEHOLDERS = new Set(["", "busy", "private", "reserved", "no title", "(no title)"]);

const trim = (v) => String(v ?? "").trim();

export function isPrivacyPlaceholder(rawTitle) {
  return PRIVACY_PLACEHOLDERS.has(trim(rawTitle).toLowerCase());
}

/** A source event's key (GoogleBusyBlocks.sourceKey): FNV-1a over calendar and event ids. */
export function sourceKey(calendarID, eventID) {
  let hash = 14695981039346656037n;
  for (const byte of new TextEncoder().encode(`${calendarID}\u001f${eventID}`)) {
    hash = BigInt.asUintN(64, (hash ^ BigInt(byte)) * 1099511628211n);
  }
  return `src-${hash.toString(16)}`;
}

export function isBananaWritten(event) {
  const p = event?.extendedProperties?.private;
  return Boolean(p && BANANA_MARKERS.has(p.bananaVariant) && trim(p.bananaItemID));
}

/**
 * Provenance of a third-party sync copy from empirically verified structured metadata.
 * Never matches broad prefixes (Reclaim tags real user events with `CONNECTED_CALENDAR`).
 */
export function externalSyncCopy(event) {
  if (isBananaWritten(event)) return null;
  const p = event?.extendedProperties?.private;
  if (!p || typeof p !== "object") return null;
  const isReclaimSync = p.reclaim_entry_source === "RECLAIM_SYNC"
    || String(p["reclaim.personalSync"] ?? "").toLowerCase() === "true";
  if (!isReclaimSync) return null;
  const sources = new Set();
  const calendarID = trim(p["reclaim.personalSync.calendarId"]);
  const eventID = trim(p["reclaim.personalSync.eventId"]);
  if (calendarID && eventID) sources.add(sourceKey(calendarID, eventID));
  return { provider: "reclaim", sources };
}
