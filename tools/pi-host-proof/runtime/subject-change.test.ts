import assert from 'node:assert/strict';
import { existsSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { build, type Plugin } from 'esbuild';
import type { Type as TypeboxType } from 'typebox';
import type { NativeModelRequest, NativeModelResult } from './types.ts';

async function loadPhoneRuntime() {
  const directory = dirname(fileURLToPath(import.meta.url));
  const upstream = resolve(process.env.PI_UPSTREAM ?? resolve(directory, '../../../../pi-upstream'));
  const packages: Record<string, string> = {
    'pi-ai': 'ai',
    'pi-telemetry': 'telemetry',
    'pi-durable': 'durable',
    'pi-schema': 'schema',
    'pi-codemode': 'codemode',
    chord: 'chord',
  };
  const plugin: Plugin = {
    name: 'upstream-source',
    setup(b) {
      b.onResolve(
        { filter: /^@earendil-works\/(pi-ai|pi-telemetry|pi-durable|pi-schema|pi-codemode|chord)(\/.*)?$/ },
        ({ path }) => {
          const [, name, suffix] = path.match(/^@earendil-works\/(pi-ai|pi-telemetry|pi-durable|pi-schema|pi-codemode|chord)(\/.*)?$/)!;
          const base = resolve(upstream, 'packages', packages[name], 'src', suffix ? suffix.slice(1) : 'index');
          return { path: existsSync(base + '.ts') ? base + '.ts' : resolve(base, 'index.ts') };
        },
      );
      b.onResolve({ filter: /^typebox$/ }, () => ({ path: resolve(upstream, 'node_modules/typebox/build/index.mjs') }));
    },
  };
  const workDir = mkdtempSync(resolve(tmpdir(), 'pi-subject-'));
  const entry = resolve(workDir, 'entry.ts');
  const outfile = resolve(workDir, 'bundle.mjs');
  writeFileSync(
    entry,
    `export { Type } from 'typebox';
export { BACKGROUND_CONTEXT } from '@earendil-works/chord/context';
export { createModels } from '@earendil-works/pi-ai/models';
export { CompactionEntry, Harness, MemoryStorage, createRegistry, defineExtension, defineTool } from '@earendil-works/pi-durable';
export { createBananaContextExtension } from ${JSON.stringify(resolve(directory, 'context-extension.ts'))};
export { bananaFoundationProvider } from ${JSON.stringify(resolve(directory, 'apple-provider.ts'))};
`,
  );
  await build({
    entryPoints: [entry],
    outfile,
    bundle: true,
    platform: 'node',
    format: 'esm',
    conditions: ['source'],
    plugins: [plugin],
    nodePaths: [resolve(upstream, 'node_modules')],
    logLevel: 'silent',
    banner: { js: "import { createRequire } from 'module'; const require = createRequire(import.meta.url);" },
  });
  return {
    cleanup: () => rmSync(workDir, { recursive: true, force: true }),
    mod: (await import(pathToFileURL(outfile).href)) as {
      Type: typeof TypeboxType;
      BACKGROUND_CONTEXT: typeof import('@earendil-works/chord/context').BACKGROUND_CONTEXT;
      createModels: typeof import('@earendil-works/pi-ai/models').createModels;
      CompactionEntry: typeof import('@earendil-works/pi-durable').CompactionEntry;
      Harness: typeof import('@earendil-works/pi-durable').Harness;
      MemoryStorage: typeof import('@earendil-works/pi-durable').MemoryStorage;
      createRegistry: typeof import('@earendil-works/pi-durable').createRegistry;
      defineExtension: typeof import('@earendil-works/pi-durable').defineExtension;
      defineTool: typeof import('@earendil-works/pi-durable').defineTool;
      createBananaContextExtension: typeof import('./context-extension.ts').createBananaContextExtension;
      bananaFoundationProvider: typeof import('./apple-provider.ts').bananaFoundationProvider;
    },
  };
}

const pendingQuestion = 'What is the subject of the email thread?';
const clock =
  'You are Banana.\n<current-clock>{"date":"2026-12-16","instant":"2026-12-16T17:00:00Z","timeZone":"America/Toronto","utcOffsetSeconds":-18000}</current-clock>';
const background = 'Background reference only; reply only OK. ' + 'The orchard has apples, pears and plums. '.repeat(190);
const meetings = [
  { title: 'Coffee with Noor', date: '2026-02-03', weekday: 'Tuesday', start: '09:00', end: '09:30', isAllDay: false },
  { title: 'Venue walkthrough', date: '2026-06-11', weekday: 'Thursday', start: '14:00', end: '15:00', isAllDay: false, myResponse: 'declined' },
  { title: 'Lunch with Noor Haddad', date: '2026-12-02', weekday: 'Wednesday', start: '12:30', end: '13:30', isAllDay: false },
];

function smallModel(log: NativeModelRequest[]) {
  let id = 0;
  const call = (name: string, args: Record<string, unknown>): NativeModelResult => ({
    content: [{ type: 'toolCall', id: 'model-' + ++id, name, arguments: args }],
  });
  return async (request: NativeModelRequest): Promise<NativeModelResult> => {
    log.push(request);
    const names = request.tools.map((tool) => tool.name);
    const latest = request.messages.findLast((m) => m.role === 'user')?.text ?? '';
    if (names[0] === 'select_capability') {
      const offered = (request.tools[0].parameters.properties?.operation?.enum as string[] | undefined) ?? [];
      const sawPendingQuestion = JSON.stringify(request.messages).includes(pendingQuestion);
      const operation =
        sawPendingQuestion && offered.includes('read_mail_thread')
          ? 'read_mail_thread'
          : /\bemail\b/i.test(latest)
            ? 'read_mail_thread'
            : /\bmeet(?:ings?)?\b|\bmet\b/i.test(latest)
              ? 'list_calendar_events'
              : 'conversation';
      return call('select_capability', {
        requestSummary: 'Classified.',
        requirements: [],
        needsUnavailableData: false,
        operation,
        section: operation === 'read_mail_thread' ? 'mail' : operation === 'conversation' ? 'assistant' : 'plan',
      });
    }
    if (names[0] === 'read_mail_thread') {
      return call('read_mail_thread', /climbing club/i.test(latest) ? { query: 'climbing club', sender: 'Omar' } : {});
    }
    if (names[0] === 'list_calendar_events') return call('list_calendar_events', { query: 'Noor', period: 'lastMonth' });
    return { content: [{ type: 'text', text: 'OK.' }] };
  };
}

async function phoneConversation(mod: Awaited<ReturnType<typeof loadPhoneRuntime>>['mod'], log: NativeModelRequest[], calendarCalls: unknown[]) {
  const models = mod.createModels();
  models.setProvider(mod.bananaFoundationProvider({ generate: smallModel(log), contextWindow: 4096 }));
  const registry = mod.createRegistry();
  registry.install(mod.createBananaContextExtension());
  const scanned = Array.from({ length: 160 }, (_, i) => `Newsletter issue ${i + 1} from the gear shop`);
  registry.install(
    mod.defineExtension({
      name: 'phone-tools',
      tools: [
        mod.defineTool({
          name: 'read_mail_thread',
          description: 'Read cached email threads.',
          parameters: mod.Type.Object(
            { query: mod.Type.Optional(mod.Type.String()), sender: mod.Type.Optional(mod.Type.String()) },
            { additionalProperties: false },
          ),
          execute: async () => ({ output: [{ type: 'text', text: JSON.stringify({ matches: [], messages: [], scanned }) }] }),
        }),
        mod.defineTool({
          name: 'list_calendar_events',
          description: 'List calendar events.',
          parameters: mod.Type.Object(
            {
              period: mod.Type.Optional(mod.Type.String()),
              query: mod.Type.Optional(mod.Type.String()),
              includeAllDay: mod.Type.Optional(mod.Type.Boolean()),
              limit: mod.Type.Optional(mod.Type.Integer()),
              cursor: mod.Type.Optional(mod.Type.String()),
            },
            { additionalProperties: false },
          ),
          execute: async (args: unknown) => {
            calendarCalls.push(args);
            const window = { start: '2025-12-16', end: '2026-12-16', timeZone: 'America/Toronto', source: 'googleLive', isComplete: true };
            return {
              output: [{ type: 'text', text: JSON.stringify({ window, items: meetings, totalCount: 3, returnedCount: 3, hasMore: false, query: 'Noor' }) }],
            };
          },
        }),
      ],
    }),
  );
  const harness = await mod.Harness.open(
    new mod.MemoryStorage(),
    {
      models,
      registry,
      settings: { compaction: { reserveTokens: 1024, keepRecentTokens: 1536, backgroundTokens: 0 } },
    },
    mod.BACKGROUND_CONTEXT,
  );
  const root = await harness.root(mod.BACKGROUND_CONTEXT, {
    agent: { model: { provider: 'apple-foundation', modelId: 'on-device' }, instructions: clock },
  });
  let request = 0;
  const ask = async (content: string) => {
    const outcome = await (await root.submit({ type: 'input', requestId: 'turn-' + ++request, content }, mod.BACKGROUND_CONTEXT)).wait(mod.BACKGROUND_CONTEXT);
    assert.equal(outcome.status, 'done');
    const entries = await root.entries({}, 100, undefined, mod.BACKGROUND_CONTEXT);
    const replies = entries.items
      .flatMap((entry) => entry.model ?? [])
      .filter((message) => message.role === 'assistant')
      .flatMap((message) => message.content.filter((part) => part.type === 'text').map((part) => (part as { text: string }).text));
    return { reply: replies[0], summaries: entries.items.filter((entry) => mod.CompactionEntry.is(entry)).length };
  };
  return { harness, ask };
}

test('on the phone, a meeting question after an unanswered email question is answered from the calendar, misspelt or not', async () => {
  const { mod, cleanup } = await loadPhoneRuntime();
  try {
    for (const [question, name] of [['How many times have I met with Noor?', 'Noor'], ['How manny times have i met with noor', 'noor']]) {
      const log: NativeModelRequest[] = [];
      const calendarCalls: unknown[] = [];
      const { harness, ask } = await phoneConversation(mod, log, calendarCalls);
      try {
        await ask(background);
        await ask(background);
        const mail = await ask('When did I last email Omar from the climbing club?');
        assert.equal(mail.reply, 'I found no matching thread on this device.\n' + pendingQuestion);
        const modelCallsBefore = log.length;
        const meeting = await ask(question);
        assert.ok(meeting.summaries > 0, 'the earlier turns were summarized');
        assert.equal(meeting.reply, '2 times in the past year. Most recent: Lunch with Noor Haddad, Wed, Dec 2.', question);
        assert.deepEqual(calendarCalls, [{ period: 'pastYear', includeAllDay: false, limit: 50, query: name }]);
        assert.equal(log.length, modelCallsBefore, 'the count needs no model call');
      } finally {
        await harness.close(mod.BACKGROUND_CONTEXT);
      }
    }
  } finally {
    cleanup();
  }
});

test('on the phone, a question on a new subject is classified without the summarized email turns', async () => {
  const { mod, cleanup } = await loadPhoneRuntime();
  try {
    const log: NativeModelRequest[] = [];
    const calendarCalls: unknown[] = [];
    const { harness, ask } = await phoneConversation(mod, log, calendarCalls);
    try {
      await ask(background);
      await ask(background);
      await ask('When did I last email Omar from the climbing club?');
      const turnStart = log.length;
      const meeting = await ask('Was Noor at any of my meetings last month?');
      assert.ok(meeting.summaries > 0, 'the earlier turns were summarized');
      const turn = log.slice(turnStart);
      assert.ok(turn.length >= 2, 'classified, then filled');
      assert.deepEqual(turn[0].messages, [{ role: 'user', text: 'Was Noor at any of my meetings last month?' }]);
      for (const request of turn) assert.doesNotMatch(JSON.stringify(request.messages), /email thread|climbing club|orchard/);
      assert.deepEqual(calendarCalls, [{ query: 'Noor', period: 'lastMonth' }]);
      assert.notEqual(meeting.reply, pendingQuestion);
      assert.equal(meeting.reply, 'OK.');
    } finally {
      await harness.close(mod.BACKGROUND_CONTEXT);
    }
  } finally {
    cleanup();
  }
});
