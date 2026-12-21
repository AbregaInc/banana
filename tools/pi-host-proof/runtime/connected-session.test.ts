import { test } from 'node:test';
import { strict as assert } from 'node:assert';
import { readFileSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import { createContext, runInContext } from 'node:vm';
import { setTimeout as wait } from 'node:timers/promises';
import type { NativeModelRequest } from './types.ts';

function ok(value: unknown) {
  return JSON.stringify({ ok: true, value });
}

function encode(value: unknown) {
  if (value === null) return { type: 'null' };
  if (typeof value === 'string') return { type: 'text', value };
  if (typeof value === 'number') return Number.isInteger(value) ? { type: 'integer', value: String(value) } : { type: 'real', value };
  if (value instanceof Uint8Array) return { type: 'blob', value: Array.from(value) };
  throw new Error('Unsupported storage value');
}

test('a build request stays in its chat and the next availability question uses the native calendar', async () => {
  const db = new DatabaseSync(':memory:');
  const requests: NativeModelRequest[] = [];
  const calls: any[] = [];
  const states: any[] = [];
  const errors: string[] = [];
  const context = createContext({
    console, crypto, performance, AbortController, AbortSignal, TextEncoder, TextDecoder, setTimeout, clearTimeout, queueMicrotask,
    nativeAgentConfiguration: '{}',
    nativeDatabasePath: ':memory:',
    nativeDatabaseOpen: () => ok(1),
    nativeDatabaseClose: () => ok(null),
    nativeDatabaseQuery: (_: number, sql: string, raw: string, mode: string) => {
      const params = JSON.parse(raw).map(({type, value}: any) =>
        type === 'integer' ? Number(value) : type === 'null' ? null : type === 'blob' ? Uint8Array.from(value) : value);
      if (mode === 'exec') { db.exec(sql); return ok([]); }
      const stmt = db.prepare(sql);
      if (mode === 'run') { stmt.run(...params); return ok([]); }
      return ok(stmt.all(...params).map(row => Object.fromEntries(Object.entries(row).map(([key,v]) => [key, encode(v)]))));
    },
    nativeLog: () => {},
    nativePublishWake: () => ok(null),
    nativeReportError: (message: string) => errors.push(message),
    nativeAgentEvent: (message: string) => states.push(JSON.parse(message)),
    nativeCurrentClock: () => JSON.stringify({ date: '2026-10-15', timeZone: 'UTC', utcOffsetSeconds: 0 }),
    nativeModelStatus: () => JSON.stringify({ available: true, reason: 'test', contextWindow: 8192 }),
    nativeModelStart: (raw: string, callback: (raw: string) => void) => {
      const model = JSON.parse(raw);
      requests.push(model);
      const part = requests.length === 1 || requests.length === 3
        ? { type: 'toolCall', id: 'call-' + requests.length, name: 'source_0_get_build_status', arguments: { branch: 'main' } }
        : { type: 'text', text: requests.length === 2 ? 'Build 134 passed.' : '2:00 PM.' };
      queueMicrotask(() => callback(ok({ content: [part] })));
      return 1;
    },
    nativeToolStart: (raw: string, callback: (raw: string) => void) => {
      calls.push(JSON.parse(raw));
      const result = calls.at(-1).name === 'find_free_time'
        ? { date: '2026-10-16', through: '2026-10-16', minimumMinutes: 30, windows: [{ date: '2026-10-16', start: '14:00', end: '14:30' }] }
        : calls.length === 1 ? { result: 'Build 134 passed.' } : { stopped: true, reason: 'Skipped' };
      queueMicrotask(() => callback(ok(result)));
      return 2;
    },
  });
  const bundle = new URL('../../../Banana/Pi/Resources/pi-agent.js', import.meta.url);
  runInContext("structuredClone = x => x === undefined ? x : JSON.parse(JSON.stringify(x))",context);
  runInContext(readFileSync(bundle, 'utf8'), context);
  function send(command: string, args: unknown) {
    return new Promise((resolve, reject) => context.bananaAgentCommand(command, JSON.stringify(args),
      (text: string, success: boolean) => success ? resolve(text) : reject(new Error(text))));
  }
  try {
    await send('activate', { selected: '' });
    const chat = states.at(-1).selected;
    await send('send', { text: 'Did the build on main pass?', requestId: 'unit-turn', connection: JSON.stringify({
      ticket: 'unit-turn', tools: [{ name: 'get_build_status', parameters: { type: 'object', properties: {branch: {type: 'string'}} } }],
    }) });
    for (let n = 0; n < 150 && (states.at(-1)?.busy || !states.at(-1)?.messages?.length); n++) await wait(15);
    assert.deepEqual(errors, []);
    const state = states.at(-1);
    assert.equal(calls.length, 1, JSON.stringify(state.messages));
    assert.equal(calls[0].arguments.chat, chat);
    assert.equal(calls[0].arguments.action, 'get_build_status');
    assert.equal(requests.length, 2);
    assert.equal(requests[1].messages.at(-1)?.role, 'toolResult');
    assert.equal(state.messages.find((m: any) => m.role === 'activity')?.connectionCall, 'unit-turn-0');
    assert.equal(state.messages.at(-1)?.text, 'Build 134 passed.');
    await send('send', { text: 'Check main again', requestId: 'unit-skip', connection: JSON.stringify({
      ticket: 'unit-skip', tools: [{ name: 'get_build_status', parameters: { type: 'object', properties: {branch: {type: 'string'}} } }],
    }) });
    for (let n = 0; n < 150 && (states.at(-1)?.busy || calls.length < 2); n++) await wait(15);
    assert.equal(requests.length, 3);
    assert.equal(states.at(-1).messages.at(-1).connectionCall, 'unit-skip-0');
    assert.equal(states.at(-1).messages.filter((m: any) => m.text.includes('Skipped')).length, 1);
    await send('send', { text: 'When am I free tomorrow afternoon for 30 minutes?', requestId: 'native-after-connection' });
    for (let n = 0; n < 150 && (states.at(-1)?.busy || calls.length < 3); n++) await wait(15);
    assert.deepEqual(errors, []);
    assert.equal(calls.length, 3);
    assert.equal(calls.at(-1).name, 'find_free_time');
    assert.equal(calls.at(-1).arguments.durationMinutes, 30);
    assert.ok(!calls.at(-1).arguments.ticket);
    assert.equal(states.at(-1).messages.some((m: any) => m.card?.kind === 'free_slots'), true);
  } finally {
    await send('deactivate', {}).catch(() => {});
    db.close();
  }
});
