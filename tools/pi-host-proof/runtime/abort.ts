import { AbortController as BaseController, AbortSignal as BaseSignal } from 'abort-controller/dist/abort-controller.mjs';

export interface PolyfillAbortSignal extends BaseSignal {
  readonly reason: unknown;
  throwIfAborted(): void;
}

// The dependency supplies EventTarget dispatch/idempotence. These are the newer DOM AbortSignal APIs Pi uses.
const reasons = new WeakMap<object, unknown>();
const owners = new WeakMap<object, AbortController>();
const abortedGetter = Object.getOwnPropertyDescriptor(BaseSignal.prototype, 'aborted')?.get;
Object.defineProperty(BaseSignal.prototype, 'reason', {
  configurable: true,
  get(this: BaseSignal) {
    abortedGetter?.call(this); // Preserve the dependency's invalid-receiver check.
    return reasons.get(this);
  },
});
(BaseSignal.prototype as PolyfillAbortSignal).throwIfAborted = function (this: PolyfillAbortSignal) {
  if (this.aborted) throw this.reason;
};

export class AbortController extends BaseController {
  declare readonly signal: PolyfillAbortSignal;
  constructor() {
    super();
    owners.set(this.signal, this);
  }
  abort(reason: unknown = new DOMException('This operation was aborted', 'AbortError')): void {
    if (this.signal.aborted) return;
    reasons.set(this.signal, reason);
    super.abort();
  }
}

const SignalCtor = BaseSignal as unknown as {
  abort(reason?: unknown): PolyfillAbortSignal;
  timeout(milliseconds: number): PolyfillAbortSignal;
  any(iterable: Iterable<PolyfillAbortSignal>): PolyfillAbortSignal;
};

SignalCtor.abort = (reason?: unknown) => {
  const controller = new AbortController();
  controller.abort(reason);
  return controller.signal;
};
SignalCtor.timeout = (milliseconds: number) => {
  if (!Number.isSafeInteger(milliseconds) || milliseconds < 0) throw new RangeError('Invalid abort timeout');
  const controller = new AbortController();
  setTimeout(() => controller.abort(new DOMException('The operation timed out', 'TimeoutError')), milliseconds);
  return controller.signal;
};
SignalCtor.any = (iterable: Iterable<PolyfillAbortSignal>) => {
  if (iterable == null || typeof (iterable as unknown as Record<symbol, unknown>)[Symbol.iterator] !== 'function') {
    throw new TypeError('Expected iterable abort signals');
  }
  const signals = Array.from(iterable);
  for (const signal of signals) abortedGetter?.call(signal);
  const aborted = signals.find((signal) => signal.aborted);
  if (aborted) return SignalCtor.abort(aborted.reason);
  const controller = new AbortController();
  const weakController = new WeakRef(controller);
  const links: Array<[PolyfillAbortSignal, () => void]> = [];
  const cleanup = () => {
    for (const [signal, listener] of links) signal.removeEventListener('abort', listener);
    links.length = 0;
  };
  for (const signal of signals) {
    const listener = () => {
      weakController.deref()?.abort(signal.reason);
      cleanup();
    };
    links.push([signal, listener]);
    signal.addEventListener('abort', listener, { once: true });
  }
  return controller.signal;
};

const ns = globalThis as Record<string, unknown>;
ns.AbortController = AbortController;
ns.AbortSignal = BaseSignal;
