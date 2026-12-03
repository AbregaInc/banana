// One HMAC key per purpose, derived from TOKEN_KEY (as booking/sign.js does), so no value made for
// one use is ever made with the root key or with another use's key.

import { fromBase64, hmacHex } from "./crypto.js";

const subtle = globalThis.crypto.subtle;
const keys = new Map();

/** HMAC(TOKEN_KEY, "banana <purpose> v1"), as bytes. @param {string} tokenKey base64 of 32 bytes */
export function derivedKey(tokenKey, purpose) {
  const id = `${tokenKey}\n${purpose}`;
  let key = keys.get(id);
  if (!key) {
    key = (async () => {
      const root = await subtle.importKey("raw", fromBase64(tokenKey), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
      return new Uint8Array(await subtle.sign("HMAC", root, new TextEncoder().encode(`banana ${purpose} v1`)));
    })();
    keys.set(id, key);
  }
  return key;
}

/** HMAC-SHA256 of `text` under the purpose's key, as hex. */
export const purposeHmac = async (tokenKey, purpose, text) => hmacHex(await derivedKey(tokenKey, purpose), text);
