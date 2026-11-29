declare module 'abort-controller/dist/abort-controller.mjs' {
  export class AbortSignal extends EventTarget {
    readonly aborted: boolean;
    onabort: ((this: AbortSignal, ev: Event) => unknown) | null;
  }
  export class AbortController {
    readonly signal: AbortSignal;
    abort(): void;
  }
}

declare module 'core-js/actual/dom-exception/index.js' {}
declare module 'core-js/actual/structured-clone.js' {}
declare module 'core-js/actual/url/index.js' {}
declare module 'core-js/actual/url-search-params/index.js' {}
declare module 'core-js/actual/queue-microtask.js' {}
