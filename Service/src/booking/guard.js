export const LIMITS = {
  slots: { limit: 120, period: 60 },
  book: { limit: 10, period: 60 },
  code: { limit: 5, period: 60 },
  api: { limit: 60, period: 60 },
  notify: { limit: 30, period: 60 },
  share: { limit: 60, period: 60 },
  reconcile: { limit: 6, period: 60 },
  senders: { limit: 60, period: 60 },
};

export const FAIL_CLOSED = new Set(["code", "senders"]);

export function workersLimits(env, { log = console.log } = {}) {
  const bindings = { slots: env.RL_SLOTS, book: env.RL_BOOK, code: env.RL_CODE, api: env.RL_API, notify: env.RL_NOTIFY, share: env.RL_SHARE, reconcile: env.RL_RECONCILE, senders: env.RL_SENDERS };
  const memory = memoryLimits();
  const told = new Set();
  return async (name, key) => {
    const binding = bindings[name];
    if (!binding) return memory(name, key);
    try { return (await binding.limit({ key: `${name}:${key}` })).success; } catch (error) {
      if (!told.has(name)) { told.add(name); log(`limit: ${name} binding failed (${error?.name ?? "error"}), ${FAIL_CLOSED.has(name) ? "refusing" : "this isolate's window"}`); }
      return FAIL_CLOSED.has(name) ? false : memory(name, key);
    }
  };
}

export function memoryLimits(now = Date.now) {
  const windows = new Map();
  return async (name, key) => {
    const rule = LIMITS[name];
    if (!rule) return true;
    const t = now(), id = `${name}:${key}`;
    let w = windows.get(id);
    if (!w || t - w.at >= rule.period * 1000) { w = { at: t, n: 0 }; windows.set(id, w); }
    if (windows.size > 50_000) windows.clear();
    return ++w.n <= rule.limit;
  };
}

export function createTurnstile(secret, fetch, { required = true } = {}) {
  if (!secret) {
    let told = false;
    const say = (what) => { if (!told) { console.log(`turnstile: no TURNSTILE_SECRET, ${what}`); told = true; } };
    if (required) return { enabled: false, missing: true, async verify() { say("every unknown browser is refused (set the secret, or TURNSTILE_SKIP=1 locally)"); return false; } };
    return { enabled: false, async verify() { say("skipped"); return true; } };
  }
  return {
    enabled: true,
    async verify(token, ip) {
      if (typeof token !== "string" || !token || token.length > 2048) return false;
      try {
        const response = await fetch("https://challenges.cloudflare.com/turnstile/v0/siteverify", {
          method: "POST", headers: { "content-type": "application/x-www-form-urlencoded" },
          body: new URLSearchParams({ secret, response: token, ...(ip ? { remoteip: ip } : {}) }).toString(),
        });
        const body = await response.json();
        return body?.success === true;
      } catch { return false; }
    },
  };
}

const FRESH = 30_000;
const STALE = 300_000;

export function workersPageCache(cache) {
  const url = (key) => `https://book-cache.invalid/${encodeURIComponent(key)}`;
  return {
    async get(key) {
      const hit = await cache.match(url(key));
      if (!hit) return null;
      let headers = {};
      try { headers = JSON.parse(hit.headers.get("x-page-headers") ?? "{}"); } catch { headers = {}; }
      return {
        html: await hit.text(), status: hit.status, headers,
        at: Number(hit.headers.get("x-rendered-at")), placeholder: hit.headers.get("x-page-nonce") || null,
      };
    },
    async put(key, { html, status, headers, at, placeholder }) {
      const meta = {
        "content-type": "text/html; charset=utf-8", "x-page-headers": JSON.stringify(headers ?? {}), "x-rendered-at": String(at),
        "cache-control": `public, max-age=${(FRESH + STALE) / 1000}`,
      };
      if (placeholder) meta["x-page-nonce"] = placeholder;
      await cache.put(url(key), new Response(html, { status, headers: meta }));
    },
    async delete(key) { await cache.delete(url(key)); },
  };
}

export function memoryPageCache() {
  const entries = new Map();
  return {
    entries,
    async get(key) { return entries.get(key) ?? null; },
    async put(key, value) { if (entries.size > 2000) entries.clear(); entries.set(key, value); },
    async delete(key) { entries.delete(key); },
  };
}

export const cacheAge = (entry, now) => (!entry ? "miss" : now - entry.at < FRESH ? "fresh" : now - entry.at < FRESH + STALE ? "stale" : "miss");

function randomToken(random) {
  let token = "";
  for (const b of (random ? random(16) : crypto.getRandomValues(new Uint8Array(16)))) token += String.fromCharCode(b);
  return btoa(token).replace(/=+$/, "");
}

function swapNonce(entry, from, to) {
  const headers = { ...(entry.headers ?? {}) };
  if (typeof headers["content-security-policy"] === "string") {
    headers["content-security-policy"] = headers["content-security-policy"].split(`'nonce-${from}'`).join(`'nonce-${to}'`);
  }
  return { ...entry, html: String(entry.html).split(`nonce="${from}"`).join(`nonce="${to}"`), headers };
}

export function cacheable(out, random) {
  const csp = out.headers?.["content-security-policy"] ?? "";
  const nonce = /'nonce-([A-Za-z0-9+/=_-]{8,})'/.exec(csp)?.[1];
  if (!nonce) return out;
  const placeholder = randomToken(random);
  return { ...swapNonce(out, nonce, placeholder), placeholder };
}

export function withFreshNonce(entry, random) {
  const { placeholder, ...rest } = entry ?? {};
  if (!placeholder) return entry;
  return swapNonce(rest, placeholder, randomToken(random));
}
