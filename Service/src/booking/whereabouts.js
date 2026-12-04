import { canonicalZone } from "./slots.js";

export const WHEREABOUTS = "plan.whereabouts";
export const WHEREABOUTS_ID = "whereabouts";
const DAY = 24 * 60 * 60_000;
export const STALE = 14 * DAY;
const LONGEST_FLIGHT = 36 * 60 * 60_000;
const MOST = 400;

const ms = (v) => (typeof v === "number" && Number.isFinite(v) ? v : typeof v === "string" && v ? Date.parse(v) : NaN);

export function whereaboutsFrom(record, now) {
  const fields = record?.v;
  if (!fields || typeof fields !== "object") return null;
  const updatedAt = ms(fields.updatedAt);
  if (!Number.isFinite(updatedAt) || now - updatedAt > STALE) return null;
  const current = canonicalZone(fields.current);
  if (!current) return null;
  const home = canonicalZone(fields.home) ?? current;
  const stays = (Array.isArray(fields.stays) ? fields.stays : []).slice(0, MOST)
    .map((s) => ({ from: ms(s?.from), to: ms(s?.to), zone: canonicalZone(s?.zone) }))
    .filter((s) => s.zone && Number.isFinite(s.from) && Number.isFinite(s.to) && s.to > s.from)
    .sort((a, b) => a.from - b.from);
  const flights = (Array.isArray(fields.flights) ? fields.flights : []).slice(0, MOST)
    .map((f) => [ms(f?.departs), ms(f?.arrives)])
    .filter(([d, a]) => Number.isFinite(d) && Number.isFinite(a) && a > d && a - d <= LONGEST_FLIGHT)
    .sort((a, b) => a[0] - b[0]);
  const firstFlight = flights.length ? flights[0][0] : Infinity;
  const raw = (t) => stays.find((s) => t >= s.from && t < s.to)?.zone ?? (t < firstFlight ? current : home);
  const points = [...new Set([firstFlight, ...stays.flatMap((s) => [s.from, s.to])].filter(Number.isFinite))].sort((a, b) => a - b);
  const segments = [];
  let from = -Infinity;
  for (const p of [...points, Infinity]) {
    const zone = raw(from !== -Infinity ? from : Number.isFinite(p) ? p - 1 : -8.64e15);
    const last = segments[segments.length - 1];
    if (last && last.zone === zone) last.to = p;
    else segments.push({ from, to: p, zone });
    from = p;
  }
  return { current, home, flights, segments, zones: [...new Set(segments.map((s) => s.zone))], updatedAt };
}

export function zoneAt(where, t) {
  const s = where.segments;
  let lo = 0, hi = s.length - 1;
  while (lo < hi) { const mid = (lo + hi + 1) >> 1; if (s[mid].from <= t) lo = mid; else hi = mid - 1; }
  return s[lo].zone;
}

export function inZoneDuring(where, zone, from, to) {
  return where.segments.some((s) => s.zone === zone && s.from < to && s.to > from);
}

export const zoneOf = (type, t) => (type?.where ? zoneAt(type.where, t) : type?.timeZone ?? "UTC");
