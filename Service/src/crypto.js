const subtle = globalThis.crypto.subtle;
const encoder = new TextEncoder();
const decoder = new TextDecoder();

export function base64url(bytes) {
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export function fromBase64(text) {
  const s = text.replace(/-/g, "+").replace(/_/g, "/").replace(/\s+/g, "");
  const bin = atob(s + "=".repeat((4 - (s.length % 4)) % 4));
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

export const hex = (bytes) => Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("");

export async function sha256Hex(text) {
  return hex(new Uint8Array(await subtle.digest("SHA-256", encoder.encode(text))));
}

export async function hmacHex(key, text) {
  const raw = typeof key === "string" ? encoder.encode(key) : key;
  const k = await subtle.importKey("raw", raw, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return hex(new Uint8Array(await subtle.sign("HMAC", k, encoder.encode(text))));
}

export const newSessionToken = (random) => base64url(random(32));

export const newSecret = (random) => base64url(random(32));

export const newId = (random) => base64url(random(16));

export function uuid(random) {
  const b = random(16);
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  const h = hex(b);
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`;
}

export function constantTimeEqual(a, b) {
  if (typeof a !== "string" || typeof b !== "string") return false;
  const x = encoder.encode(a);
  const y = encoder.encode(b);
  let diff = x.length ^ y.length;
  for (let i = 0; i < Math.max(x.length, y.length); i++) diff |= (x[i] ?? 0) ^ (y[i] ?? 0);
  return diff === 0;
}

export function createVault(tokenKey, random) {
  let key;
  const getKey = () => {
    if (!key) {
      if (!tokenKey) throw new Error("TOKEN_KEY is not set");
      const raw = fromBase64(tokenKey);
      if (raw.length !== 32) throw new Error("TOKEN_KEY must be 32 bytes, base64");
      key = subtle.importKey("raw", raw, { name: "AES-GCM" }, false, ["encrypt", "decrypt"]);
    }
    return key;
  };
  return {
    async seal(sub, plain) {
      const iv = random(12);
      const sealed = await subtle.encrypt({ name: "AES-GCM", iv, additionalData: encoder.encode(`google:${sub}`) },
        await getKey(), encoder.encode(plain));
      return `v1.${base64url(iv)}.${base64url(new Uint8Array(sealed))}`;
    },
    async open(sub, value) {
      const [version, iv, data] = String(value).split(".");
      if (version !== "v1" || !iv || !data) throw new Error("unknown sealed value");
      const plain = await subtle.decrypt({ name: "AES-GCM", iv: fromBase64(iv), additionalData: encoder.encode(`google:${sub}`) },
        await getKey(), fromBase64(data));
      return decoder.decode(plain);
    },
    async sealBytes(aad, bytes) {
      const iv = random(12);
      const sealed = new Uint8Array(await subtle.encrypt({ name: "AES-GCM", iv, additionalData: encoder.encode(aad) }, await getKey(), bytes));
      const out = new Uint8Array(13 + sealed.length);
      out[0] = 1; out.set(iv, 1); out.set(sealed, 13);
      return out;
    },
    async openBytes(aad, bytes) {
      if (!(bytes instanceof Uint8Array) || bytes.length < 29 || bytes[0] !== 1) throw new Error("unknown sealed value");
      return new Uint8Array(await subtle.decrypt({ name: "AES-GCM", iv: bytes.slice(1, 13), additionalData: encoder.encode(aad) },
        await getKey(), bytes.slice(13)));
    },
  };
}
