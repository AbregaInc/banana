import { lookup as dnsLookup } from "node:dns/promises";
import { request as httpsRequest } from "node:https";
import { isIP } from "node:net";
import { Readable } from "node:stream";

function parseIpv4(address) {
  const parts = address.split(".");
  if (parts.length !== 4) return null;
  const octets = [];
  for (const part of parts) {
    if (!/^(0|[1-9]\d{0,2})$/.test(part)) return null;
    const value = Number(part);
    if (value > 255) return null;
    octets.push(value);
  }
  return octets;
}

function isGlobalIpv4(address) {
  const octets = parseIpv4(address);
  if (!octets) return false;
  const [a, b, c] = octets;
  if (a === 0 || a === 10 || a === 127 || a >= 224) return false;
  if (a === 100 && b >= 64 && b <= 127) return false;
  if (a === 169 && b === 254) return false;
  if (a === 172 && b >= 16 && b <= 31) return false;
  if (a === 192 && b === 168) return false;
  if (a === 192 && b === 0 && (c === 0 || c === 2)) return false;
  if (a === 198 && (b === 18 || b === 19)) return false;
  if (a === 198 && b === 51 && c === 100) return false;
  if (a === 203 && b === 0 && c === 113) return false;
  return true;
}

function parseIpv6(address) {
  if (address.includes("%")) return null;
  let text = address.toLowerCase();
  if (text.includes(".")) {
    const lastColon = text.lastIndexOf(":");
    if (lastColon < 0) return null;
    const octets = parseIpv4(text.slice(lastColon + 1));
    if (!octets) return null;
    const hi = ((octets[0] << 8) | octets[1]).toString(16);
    const lo = ((octets[2] << 8) | octets[3]).toString(16);
    text = `${text.slice(0, lastColon + 1)}${hi}:${lo}`;
  }
  const halves = text.split("::");
  if (halves.length > 2) return null;
  const left = halves[0] ? halves[0].split(":") : [];
  const right = halves.length === 2 && halves[1] ? halves[1].split(":") : [];
  if (halves.length === 1 && left.length !== 8) return null;
  if (halves.length === 2 && left.length + right.length >= 8) return null;
  const missing = halves.length === 2 ? 8 - left.length - right.length : 0;
  const raw = [...left, ...Array(missing).fill("0"), ...right];
  if (raw.length !== 8) return null;
  const groups = [];
  for (const part of raw) {
    if (!/^[0-9a-f]{1,4}$/.test(part)) return null;
    groups.push(Number.parseInt(part, 16));
  }
  return groups;
}

function isGlobalIpv6(address) {
  const groups = parseIpv6(address);
  if (!groups) return false;
  const [g0, g1, g2] = groups;
  if ((g0 & 0xe000) !== 0x2000) return false;
  if (g0 === 0x2001 && g1 === 0x0db8) return false;
  if (g0 === 0x2001 && g1 === 0x0002 && g2 === 0x0000) return false;
  if (g0 === 0x2001 && ((g1 & 0xfff0) === 0x0010 || (g1 & 0xfff0) === 0x0020)) return false;
  if (g0 === 0x2002) return false;
  return true;
}

export function isGlobalIp(address) {
  if (typeof address !== "string" || !address) return false;
  const family = isIP(address);
  if (family === 4) return isGlobalIpv4(address);
  if (family === 6) return isGlobalIpv6(address);
  return false;
}

function responseHeaders(res) {
  const headers = new Headers();
  if (Array.isArray(res.rawHeaders)) {
    for (let i = 0; i + 1 < res.rawHeaders.length; i += 2) {
      headers.append(res.rawHeaders[i], res.rawHeaders[i + 1]);
    }
    return headers;
  }
  for (const [name, value] of Object.entries(res.headers ?? {})) {
    if (Array.isArray(value)) {
      for (const item of value) headers.append(name, String(item));
    } else if (value !== undefined) {
      headers.append(name, String(value));
    }
  }
  return headers;
}

function requestHeaders(input) {
  if (!input) return {};
  return Object.fromEntries(new Headers(input).entries());
}

function pinLookup(records) {
  return (_hostname, options, callback) => {
    const cb = typeof options === "function" ? options : callback;
    const opts = typeof options === "function" ? {} : (options ?? {});
    const matched = opts.family ? records.filter((r) => r.family === opts.family) : records;
    if (matched.length === 0) return cb(new Error("outbound: address family unavailable"));
    if (opts.all) return cb(null, matched.map((r) => ({ address: r.address, family: r.family })));
    return cb(null, matched[0].address, matched[0].family);
  };
}

export function createSafeOutbound({ lookup = dnsLookup, request = httpsRequest } = {}) {
  return async function safeOutbound(input, init = {}) {
    if (init.signal?.aborted) throw new Error("outbound: aborted");
    let target;
    try { target = new URL(input); } catch { throw new Error("outbound: invalid url"); }
    if (target.protocol !== "https:" || target.username || target.password) {
      throw new Error("outbound: unsupported url");
    }
    const host = target.hostname.replace(/^\[|\]$/g, "");
    const literalFamily = isIP(host);
    let resolved;
    if (literalFamily) {
      resolved = [{ address: host, family: literalFamily }];
    } else {
      const { signal } = init;
      let abort;
      try {
        const pending = lookup(host, { all: true });
        resolved = signal ? await Promise.race([pending, new Promise((_, reject) => {
          abort = () => reject(signal.reason);
          signal.addEventListener("abort", abort, { once: true });
          if (signal.aborted) abort();
        })]) : await pending;
      } catch {
        throw new Error(signal?.aborted ? "outbound: aborted" : "outbound: dns lookup failed");
      } finally {
        if (abort) signal.removeEventListener("abort", abort);
      }
    }
    if (init.signal?.aborted) throw new Error("outbound: aborted");
    if (!Array.isArray(resolved) || resolved.length === 0) {
      throw new Error("outbound: dns lookup failed");
    }
    const pinned = [];
    for (const entry of resolved) {
      const address = entry?.address;
      const family = isIP(address);
      if (!family || !isGlobalIp(address)) throw new Error("outbound: address blocked");
      pinned.push({ address, family });
    }
    const servername = host.replace(/\.$/, "");
    return new Promise((resolve, reject) => {
      let settled = false;
      const fail = (error) => {
        if (settled) return;
        settled = true;
        reject(error);
      };
      const req = request(target, {
        method: init.method ?? "GET",
        headers: requestHeaders(init.headers),
        signal: init.signal,
        agent: false,
        lookup: pinLookup(pinned),
        servername,
      }, (res) => {
        if (settled) { res.destroy(); return; }
        settled = true;
        const status = res.statusCode ?? 0;
        if (status < 200 || status > 599) {
          res.destroy();
          reject(new Error("outbound: invalid response"));
          return;
        }
        const headers = responseHeaders(res);
        if (status === 204 || status === 205 || status === 304 || (status >= 300 && status < 400)) {
          res.destroy();
          resolve(new Response(null, { status, headers }));
          return;
        }
        resolve(new Response(Readable.toWeb(res), { status, headers }));
      });
      req.on("error", () => fail(new Error("outbound: request failed")));
      req.end(init.body ?? undefined);
    });
  };
}

export const safeOutbound = createSafeOutbound();
