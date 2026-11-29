// Native host functions and configuration injected into JavaScriptCore by Banana's AppleRuntimeHost.
declare var nativeAgentConfiguration: string;
declare var nativeDatabasePath: string;
declare var nativeMode: string;

declare function nativeLog(message: string): void;
declare function nativeReportError(message: string): void;
declare function nativeSetTimeout(callback: () => void, delayMs: number): number;
declare function nativeClearTimeout(id: number): void;
declare function nativeMonotonicMilliseconds(): number;
declare function nativeRandom(byteLength: number): string;

declare function nativeDatabaseOpen(path: string): string;
declare function nativeDatabaseQuery(id: number, sql: string, paramsJson: string, mode: 'exec' | 'run' | 'rows'): string;
declare function nativeDatabaseClose(id: number): string;

declare function nativeCurrentClock(): string;
declare function nativeModelStatus(): string;
declare var nativeModelStart: (requestJson: string, callback: (rawResult: string) => void) => number;
declare var nativeModelCancel: (id: number) => void;
declare function nativeModelValidateSchema(schemaJson: string): string;
declare var nativeToolStart: (requestJson: string, callback: (rawResult: string) => void) => string | number;
declare var nativeToolCancel: (id: string | number) => void;
declare function nativeAgentEvent(eventJson: string): void;

declare function nativeDouble(value: number): number;
declare function nativeReportedErrors(): string;
declare function nativeHostResources(): string;
declare function nativeLifecycleSnapshot(json: string): string;
declare function nativeReadWake(): string;
declare function nativePublishWake(json: string): string;

declare var bananaAgentCommand: ((operation: string, raw: string, done: (value: string, ok: boolean) => void) => void) | undefined;
declare var bananaMailReply: ((raw: string, done: (result: string) => void) => void) | undefined;
declare var runPiSmoke: (() => Promise<unknown>) | undefined;
declare var piSetForeground: ((active: boolean, done: (error: string, ok: boolean) => void) => void) | undefined;
