import { base64url, fromBase64, sha256Hex } from "./crypto.js";

const HOSTS = { production: "api.push.apple.com", development: "api.sandbox.push.apple.com" };
const JWT_LIFETIME = 50 * 60 * 1000;
const JWT_GAP = 20 * 60 * 1000;

const encoder = new TextEncoder();
const json64 = (value) => base64url(encoder.encode(JSON.stringify(value)));

export function pemBytes(pem) {
  const body = String(pem).replace(/\\n/g, "\n").replace(/-----[^-]+-----/g, "").replace(/\s+/g, "");
  return fromBase64(body);
}

const TOKEN_REFUSALS = new Set(["ExpiredProviderToken", "InvalidProviderToken", "MissingProviderToken", "UnrelatedKeyIdInToken"]);

export function sharedProviderTokens(db, vault) {
  const aad = (keyId) => `apns:${keyId}`;
  async function read(keyId) {
    const row = await db.first("SELECT token, token_sha256 AS hash, issued_at AS issuedAt FROM apns_provider_tokens WHERE key_id = ?", keyId);
    if (!row) return null;
    if (!row.hash) {
      await db.run("DELETE FROM apns_provider_tokens WHERE key_id = ? AND token_sha256 IS NULL", keyId);
      return null;
    }
    try { return { token: await vault.open(aad(keyId), row.token), issuedAt: row.issuedAt }; }
    catch { return null; }
  }
  return {
    read,
    async offer(keyId, token, issuedAt, { gap, replacing = null }) {
      await db.run(`INSERT INTO apns_provider_tokens (key_id, token, token_sha256, issued_at) VALUES (?, ?, ?, ?)
        ON CONFLICT (key_id) DO UPDATE SET token = excluded.token, token_sha256 = excluded.token_sha256, issued_at = excluded.issued_at
        WHERE apns_provider_tokens.issued_at <= ? OR apns_provider_tokens.token_sha256 = ? OR apns_provider_tokens.token_sha256 IS NULL`,
        keyId, await vault.seal(aad(keyId), token), await sha256Hex(token), issuedAt, issuedAt - gap, replacing ? await sha256Hex(replacing) : "");
      return read(keyId);
    },
  };
}

export function createApns(config, fetch, now = Date.now, tokens = null) {
  let key;
  let jwt = null;
  let jwtAt = 0;
  let refused = null;

  async function mint() {
    if (!config.apnsKey || !config.apnsKeyId || !config.apnsTeamId) throw new Error("APNs key is not set");
    key ??= crypto.subtle.importKey("pkcs8", pemBytes(config.apnsKey), { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
    const issuedAt = now();
    const input = `${json64({ alg: "ES256", kid: config.apnsKeyId })}.${json64({ iss: config.apnsTeamId, iat: Math.floor(issuedAt / 1000) })}`;
    const signature = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, await key, encoder.encode(input));
    return { token: `${input}.${base64url(new Uint8Array(signature))}`, issuedAt };
  }
  const usable = (stored) => stored && typeof stored.token === "string" && stored.token !== refused
    && now() - Number(stored.issuedAt) < JWT_LIFETIME;
  const adopt = (stored) => { jwt = stored.token; jwtAt = Number(stored.issuedAt); return jwt; };

  async function bearer() {
    if (jwt && now() - jwtAt < JWT_LIFETIME) return jwt;
    if (tokens && config.apnsKeyId) {
      try { const stored = await tokens.read(config.apnsKeyId); if (usable(stored)) return adopt(stored); }
      catch (error) { console.log(`apns: shared token unreadable (${error.name})`); }
    }
    const made = await mint();
    if (tokens && config.apnsKeyId) {
      try {
        const kept = await tokens.offer(config.apnsKeyId, made.token, made.issuedAt, { gap: JWT_GAP, replacing: refused });
        if (usable(kept)) return adopt(kept);
      } catch (error) { console.log(`apns: shared token not stored (${error.name})`); }
    }
    return adopt(made);
  }

  return {
    bearer,

    async send({ token, env, topic, payload, collapseId, pushType = "background", priority }) {
      const host = HOSTS[env] ?? HOSTS.production;
      const headers = {
        authorization: `bearer ${await bearer()}`,
        "apns-topic": topic,
        "apns-push-type": pushType,
        "apns-priority": String(priority ?? (pushType === "alert" ? 10 : 5)),
        "content-type": "application/json",
      };
      if (collapseId) headers["apns-collapse-id"] = collapseId;
      const response = await fetch(`https://${host}/3/device/${token}`, { method: "POST", headers, body: JSON.stringify(payload) });
      let reason = null;
      if (!response.ok) {
        try { reason = (await response.json()).reason ?? null; } catch { reason = null; }
        if (response.status === 403 && TOKEN_REFUSALS.has(reason)) { refused = jwt; jwt = null; }
        else if (response.status === 429 && reason === "TooManyProviderTokenUpdates" && tokens) jwt = null;
      }
      return { ok: response.ok, status: response.status, reason };
    },
  };
}
