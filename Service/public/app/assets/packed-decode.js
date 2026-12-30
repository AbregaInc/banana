import { lzfseDecompress } from './vendor/lzfse.js';

export function decodePacked(buffer, marker = false) {
  const bytes = buffer instanceof Uint8Array ? buffer : new Uint8Array(buffer);
  let data = bytes;
  if (marker) {
    if (new TextDecoder().decode(bytes.subarray(0, 6)) === 'LZFSE1') {
      data = lzfseDecompress(bytes.subarray(6));
    }
  } else {
    data = lzfseDecompress(bytes);
  }
  return JSON.parse(new TextDecoder().decode(data));
}
