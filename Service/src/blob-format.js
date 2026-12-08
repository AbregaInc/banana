// Prefix and record framing checks for the files written by the six native sync adapters.
const ascii = new TextDecoder("latin1");
function matches(type, bytes, size) {
  const header = ascii.decode(bytes);
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.length);
  switch (type) {
    case "food.mealPhoto":
      return bytes[0] === 255 && bytes[1] === 216 && bytes[2] === 255;
    case "notes.voiceNote":
      return bytes.length >= 16 && header.slice(4, 8) === "ftyp"
        && ["M4A ", "mp42", "isom", "mp41"].includes(header.slice(8, 12));
    case "podcast.transcript":
      return /^bvx[12n-]/.test(header);
    case "health.snapshot":
      return /^LZFSE1bvx[12n-]/.test(header) || /^\s*\{/.test(header);
    case "podcast.listen":
      return size > 0 && size % 24 === 0 && bytes.length >= 24
        && Math.abs(view.getFloat64(0, true)) <= 90 && Math.abs(view.getFloat64(8, true)) <= 180
        && Number.isFinite(view.getFloat64(16, true));
    case "health.workout":
      return size === 0 || (size % 33 === 0 && bytes.length >= 33 && bytes[0] <= 22
        && Number.isFinite(view.getFloat64(1, true)));
    default:
      return false;
  }
}

export async function matchesBlobFormat(type, stream, size) {
  const prefix = new Uint8Array(33);
  let used = 0;
  const reader = stream?.getReader();
  if (reader) {
    try {
      while (used < prefix.length) {
        const { value, done } = await reader.read();
        if (done) break;
        const part = value.subarray(0, prefix.length - used);
        prefix.set(part, used);
        used += part.length;
      }
    } finally {
      // A cloned request shares its source with the upload. Its cancellation settles
      // once the other branch finishes, so it must not block the storage write.
      reader.cancel().catch(() => {});
      reader.releaseLock();
    }
  }
  return matches(type, prefix.subarray(0, used), size);
}
