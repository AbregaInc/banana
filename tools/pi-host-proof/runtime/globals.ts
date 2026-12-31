(globalThis as Record<string, any>).self = globalThis;
globalThis.console = Object.fromEntries(['log', 'info', 'warn', 'error', 'debug'].map((level) => [level,
  (...args: unknown[]) => nativeLog(args.map(String).join(' '))])) as unknown as Console;
globalThis.console.assert = (condition?: boolean, ...args: unknown[]) => {
  if (!condition) nativeLog(`Assertion failed: ${args.map(String).join(' ')}`);
};
globalThis.reportError = (error: unknown) => {
  const err = error as { stack?: string } | undefined;
  nativeReportError(`${String(error)}${err?.stack ? `\n${err.stack}` : ''}`);
};
globalThis.setTimeout = ((callback: (...args: any[]) => void, delay: unknown = 0, ...args: any[]) => {
  if (typeof callback !== 'function') throw new TypeError('The Apple Pi host accepts function timers only');
  const milliseconds = Number(delay);
  return nativeSetTimeout(() => callback(...args), Number.isFinite(milliseconds) ? Math.max(0, Math.min(2147483647, milliseconds)) : 0);
}) as unknown as typeof globalThis.setTimeout;
globalThis.clearTimeout = ((id: unknown) => nativeClearTimeout(Number(id))) as unknown as typeof globalThis.clearTimeout;
globalThis.setImmediate = ((callback: (...args: any[]) => void, ...args: any[]) => {
  if (typeof callback !== 'function') throw new TypeError('The Apple Pi host accepts function immediates only');
  return nativeSetTimeout(() => callback(...args), 0);
}) as unknown as typeof globalThis.setImmediate;
globalThis.clearImmediate = ((id: unknown) => nativeClearTimeout(Number(id))) as unknown as typeof globalThis.clearImmediate;
globalThis.performance = Object.freeze({ now: () => nativeMonotonicMilliseconds() }) as unknown as Performance;
globalThis.crypto = Object.freeze({
  getRandomValues<T extends ArrayBufferView>(array: T): T {
    const integerViews = ['Int8Array', 'Uint8Array', 'Uint8ClampedArray', 'Int16Array', 'Uint16Array', 'Int32Array', 'Uint32Array', 'BigInt64Array', 'BigUint64Array'];
    const ns = globalThis as Record<string, any>;
    const valid = ArrayBuffer.isView(array) && integerViews.some((name) => array instanceof ns[name]);
    if (!valid) throw new DOMException('Expected an integer typed array', 'TypeMismatchError');
    if (array.byteLength > 65536) throw new DOMException('Random values exceed 65536 bytes', 'QuotaExceededError');
    const bytes = JSON.parse(nativeRandom(array.byteLength)) as number[] & { error?: string };
    if (bytes.error) throw new Error(bytes.error);
    new Uint8Array(array.buffer, array.byteOffset, array.byteLength).set(bytes);
    return array;
  },
}) as unknown as Crypto;
