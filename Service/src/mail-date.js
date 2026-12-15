export const MAX_FUTURE_SKEW_MS = 5 * 60 * 1000;

const MONTHS = new Map([
  ["jan", 0], ["feb", 1], ["mar", 2], ["apr", 3], ["may", 4], ["jun", 5],
  ["jul", 6], ["aug", 7], ["sep", 8], ["oct", 9], ["nov", 10], ["dec", 11],
]);

const ZONES = new Map([
  ["ut", 0], ["utc", 0], ["gmt", 0], ["z", 0],
  ["edt", -240], ["est", -300], ["cdt", -300], ["cst", -360],
  ["mdt", -360], ["mst", -420], ["pdt", -420], ["pst", -480],
]);

function stripComments(input) {
  let out = "";
  let depth = 0;
  let escaped = false;
  for (let i = 0; i < input.length; i++) {
    const ch = input[i];
    if (escaped) {
      escaped = false;
      if (depth === 0) out += ch;
      continue;
    }
    if (ch === "\\" && depth > 0) {
      escaped = true;
      continue;
    }
    if (ch === "(") {
      if (depth === 0) out += " ";
      depth++;
      continue;
    }
    if (ch === ")" && depth > 0) {
      depth--;
      if (depth === 0) out += " ";
      continue;
    }
    if (depth === 0) out += ch;
  }
  return out;
}

export function parseRFC5322Date(raw) {
  if (typeof raw !== "string") return null;
  const cleaned = stripComments(raw).replace(/\s+/g, " ").trim();
  if (!cleaned) return null;
  const match = /^(?:(?:mon|tue|wed|thu|fri|sat|sun)\s*,\s*)?(\d{1,2})\s+([a-z]{3})\s+(\d{2}|\d{4})\s+(\d{1,2}):(\d{2})(?::(\d{2}))?(?:\s+([+-]\d{2}:?\d{2}|[a-z]{1,5}))?$/i.exec(cleaned);
  if (!match) return null;
  const day = Number(match[1]);
  const month = MONTHS.get(match[2].toLowerCase());
  const rawYear = match[3];
  let year = Number(rawYear);
  if (rawYear.length === 2) year += year < 50 ? 2000 : 1900;
  const hour = Number(match[4]);
  const minute = Number(match[5]);
  const rawSecond = match[6] === undefined ? 0 : Number(match[6]);
  const second = rawSecond === 60 ? 59 : rawSecond;
  if (month === undefined || year < 1970 || day < 1 || day > 31 || hour > 23 || minute > 59 || rawSecond > 60) {
    return null;
  }
  const zoneToken = match[7];
  let offsetMinutes = 0;
  if (zoneToken !== undefined) {
    if (/^[+-]\d{2}:?\d{2}$/.test(zoneToken)) {
      const sign = zoneToken[0] === "-" ? -1 : 1;
      const digits = zoneToken.slice(1).replace(":", "");
      const zh = Number(digits.slice(0, 2));
      const zm = Number(digits.slice(2, 4));
      if (zh > 23 || zm > 59) return null;
      offsetMinutes = sign * (zh * 60 + zm);
    } else {
      const named = ZONES.get(zoneToken.toLowerCase());
      if (named === undefined) return null;
      offsetMinutes = named;
    }
  }
  const utc = Date.UTC(year, month, day, hour, minute, second);
  const check = new Date(utc);
  if (check.getUTCFullYear() !== year
      || check.getUTCMonth() !== month
      || check.getUTCDate() !== day
      || check.getUTCHours() !== hour
      || check.getUTCMinutes() !== minute) {
    return null;
  }
  return utc - offsetMinutes * 60_000;
}

export function topReceivedDate(headers) {
  if (!Array.isArray(headers)) return null;
  const header = headers.find((h) => typeof h?.name === "string" && h.name.toLowerCase() === "received" && typeof h?.value === "string");
  if (!header) return null;
  const semicolon = header.value.lastIndexOf(";");
  if (semicolon < 0) return null;
  return parseRFC5322Date(header.value.slice(semicolon + 1));
}

export function effectiveMessageDate(message, { now } = {}) {
  const raw = message?.internalDate;
  const parsedInternal = raw === null || raw === undefined || raw === "" ? null : Number(raw);
  const internal = parsedInternal !== null && Number.isFinite(parsedInternal) ? parsedInternal : null;
  const received = topReceivedDate(message?.payload?.headers);
  if (received !== null && (now === null || now === undefined || received <= now + MAX_FUTURE_SKEW_MS)) {
    return internal === null ? received : Math.max(internal, received);
  }
  return internal;
}
