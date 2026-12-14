import { fromBase64, hmacHex } from "./crypto.js";

const subtle = globalThis.crypto.subtle;
const keys = new Map();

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

export const purposeHmac = async (tokenKey, purpose, text) => hmacHex(await derivedKey(tokenKey, purpose), text);

export async function accountKey(tokenKey, purpose, account) {
  const root = await subtle.importKey("raw", await derivedKey(tokenKey, purpose), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const bytes = new Uint8Array(await subtle.sign("HMAC", root, new TextEncoder().encode(String(account))));
  let text = "";
  for (const b of bytes) text += String.fromCharCode(b);
  return btoa(text);
}
