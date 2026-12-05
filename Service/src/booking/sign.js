import { base64url, constantTimeEqual, fromBase64 } from "../crypto.js";

const encoder = new TextEncoder();
const decoder = new TextDecoder();
const subtle = globalThis.crypto.subtle;

export function createSigner(tokenKey) {
  const keys = new Map();
  function key(purpose) {
    let k = keys.get(purpose);
    if (!k) {
      k = (async () => {
        const root = await subtle.importKey("raw", fromBase64(tokenKey), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
        const derived = new Uint8Array(await subtle.sign("HMAC", root, encoder.encode(`banana booking ${purpose} v1`)));
        return subtle.importKey("raw", derived, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
      })();
      keys.set(purpose, k);
    }
    return k;
  }
  const mac = async (purpose, text, bytes = 16) =>
    base64url(new Uint8Array(await subtle.sign("HMAC", await key(purpose), encoder.encode(text))).slice(0, bytes));

  return {
    manage: (id) => mac("manage", id),
    async openManage(ref) {
      const m = /^([A-Za-z0-9_-]{22})\.([A-Za-z0-9_-]{22})$/.exec(String(ref ?? ""));
      if (!m) return null;
      return constantTimeEqual(await mac("manage", m[1]), m[2]) ? m[1] : null;
    },
    csrf: (sessionHash) => mac("csrf", sessionHash ?? "none"),
    ip: (address) => mac("ip", String(address ?? ""), 12),
    code: (email, code) => mac("code", `${email}\n${code}`, 32),
    async seal(purpose, value, expiresAt) {
      const payload = base64url(encoder.encode(JSON.stringify({ v: value, e: expiresAt })));
      return `${payload}.${await mac(purpose, payload)}`;
    },
    async unseal(purpose, sealed, now) {
      const [payload, sig] = String(sealed ?? "").split(".");
      if (!payload || !sig || payload.length > 16_384) return null;
      if (!constantTimeEqual(await mac(purpose, payload), sig)) return null;
      try {
        const { v, e } = JSON.parse(decoder.decode(fromBase64(payload)));
        return Number(e) > now ? v : null;
      } catch { return null; }
    },
  };
}
