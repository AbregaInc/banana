import assert from 'node:assert/strict';
import { existsSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';
import type { Message } from '@earendil-works/pi-ai';
import { build, type Plugin } from 'esbuild';
import type { Type as TypeboxType } from 'typebox';

async function loadDurableContextRuntime() {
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
          const match = path.match(
            /^@earendil-works\/(pi-ai|pi-telemetry|pi-durable|pi-schema|pi-codemode|chord)(\/.*)?$/,
          );
          const [, name, suffix] = match!;
          const base = resolve(upstream, 'packages', packages[name], 'src', suffix ? suffix.slice(1) : 'index');
          return { path: existsSync(base + '.ts') ? base + '.ts' : resolve(base, 'index.ts') };
        },
      );
      b.onResolve({ filter: /^typebox$/ }, () => ({ path: resolve(upstream, 'node_modules/typebox/build/index.mjs') }));
    },
  };
  const workDir = mkdtempSync(resolve(tmpdir(), 'pi-ctx-ext-'));
  const entry = resolve(workDir, 'entry.ts');
  const outfile = resolve(workDir, 'bundle.mjs');
  writeFileSync(
    entry,
    `export { Type } from 'typebox';
export { BACKGROUND_CONTEXT } from '@earendil-works/chord/context';
export { createModels } from '@earendil-works/pi-ai/models';
export { fauxAssistantMessage, fauxProvider, fauxToolCall } from '@earendil-works/pi-ai/providers/faux';
export { CompactionEntry, Harness, MemoryStorage, createRegistry, defineExtension, defineTool } from '@earendil-works/pi-durable';
export { buildDeterministicCompactionSummary, createBananaContextExtension, prunePiMessages } from ${JSON.stringify(resolve(directory, 'context-extension.ts'))};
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
      fauxAssistantMessage: typeof import('@earendil-works/pi-ai/providers/faux').fauxAssistantMessage;
      fauxProvider: typeof import('@earendil-works/pi-ai/providers/faux').fauxProvider;
      fauxToolCall: typeof import('@earendil-works/pi-ai/providers/faux').fauxToolCall;
      CompactionEntry: typeof import('@earendil-works/pi-durable').CompactionEntry;
      Harness: typeof import('@earendil-works/pi-durable').Harness;
      MemoryStorage: typeof import('@earendil-works/pi-durable').MemoryStorage;
      createRegistry: typeof import('@earendil-works/pi-durable').createRegistry;
      defineExtension: typeof import('@earendil-works/pi-durable').defineExtension;
      defineTool: typeof import('@earendil-works/pi-durable').defineTool;
      buildDeterministicCompactionSummary: typeof import('./context-extension.ts').buildDeterministicCompactionSummary;
      createBananaContextExtension: typeof import('./context-extension.ts').createBananaContextExtension;
      prunePiMessages: typeof import('./context-extension.ts').prunePiMessages;
    },
  };
}

test('buildDeterministicCompactionSummary structures assistant history without leaking email bodies', async () => {
  const { mod, cleanup } = await loadDurableContextRuntime();
  try {
    const messages: Message[] = [
      { role: 'user', content: [{ type: 'text', text: 'Plan my Tuesday schedule and check Maya email.' }], timestamp: 1 },
      {
        role: 'assistant',
        content: [
          { type: 'toolCall', id: 'tc-cal', name: 'list_calendar_events', arguments: { startDate: '2026-12-01', endDate: '2026-12-01' } },
          { type: 'toolCall', id: 'tc-mail', name: 'read_mail_thread', arguments: { query: 'API timeline', mailbox: 'inbox' } },
        ],
        api: 'banana-apple-foundation',
        provider: 'apple-foundation',
        model: 'on-device',
        stopReason: 'toolUse',
        usage: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, totalTokens: 0, cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, total: 0 } },
        timestamp: 2,
      },
      {
        role: 'toolResult',
        toolCallId: 'tc-cal',
        toolName: 'list_calendar_events',
        content: [{ type: 'text', text: JSON.stringify({ date: '2026-12-01', totalCount: 1, items: [{ title: 'Team Standup', date: '2026-12-01' }] }) }],
        isError: false,
        timestamp: 3,
      },
      {
        role: 'toolResult',
        toolCallId: 'tc-mail',
        toolName: 'read_mail_thread',
        content: [{ type: 'text', text: JSON.stringify({ matches: [{ subject: 'Confidential', excerpt: 'SECRET_MAIL_BODY_DO_NOT_LEAK' }] }) }],
        isError: false,
        timestamp: 4,
      },
      {
        role: 'assistant',
        content: [{ type: 'text', text: 'Standup is at 09:30 and Maya asked for the updated timeline.' }],
        api: 'banana-apple-foundation',
        provider: 'apple-foundation',
        model: 'on-device',
        stopReason: 'stop',
        usage: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, totalTokens: 0, cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, total: 0 } },
        timestamp: 5,
      },
    ];

    const summary = mod.buildDeterministicCompactionSummary(messages, {
      instructions: 'Focus on commitments',
      maxChars: 900,
      extraSections: [() => '## Pluggable Section\n- Active module: Plan + Email'],
    });
    assert.match(summary, /## Session Context/);
    assert.match(summary, /## User Requests/);
    assert.match(summary, /## Data Checked/);
    assert.match(summary, /list_calendar_events 2026-12-01: 1 event\(s\)/);
    assert.match(summary, /read_mail_thread \(mailbox=inbox, query="API timeline"\): 1 thread\(s\)/);
    assert.match(summary, /## Recent Decisions & Answers/);
    assert.match(summary, /## Pluggable Section/);
    assert.doesNotMatch(summary, /SECRET_MAIL_BODY_DO_NOT_LEAK/);
    assert.ok(summary.length <= 900);
  } finally {
    cleanup();
  }
});

test('createBananaContextExtension hooks CompactionTask.beforeCompact with zero extra LLM calls', async () => {
  const { mod, cleanup } = await loadDurableContextRuntime();
  try {
    let modelCalls = 0;
    const faux = mod.fauxProvider();
    faux.setResponses([
      () => {
        modelCalls++;
        return mod.fauxAssistantMessage('First reply.');
      },
      () => {
        modelCalls++;
        return mod.fauxAssistantMessage('Second reply.');
      },
      () => {
        modelCalls++;
        return mod.fauxAssistantMessage('Post-compaction reply.');
      },
    ]);
    const models = mod.createModels();
    models.setProvider(faux.provider);
    const registry = mod.createRegistry();
    registry.install(mod.createBananaContextExtension());

    const harness = await mod.Harness.open(
      new mod.MemoryStorage(),
      {
        models,
        registry,
        settings: { compaction: { reserveTokens: 20, keepRecentTokens: 1, backgroundTokens: 0 } },
      },
      mod.BACKGROUND_CONTEXT,
    );
    try {
      const root = await harness.root(mod.BACKGROUND_CONTEXT, {
        agent: { model: { provider: 'faux', modelId: 'faux-1' }, instructions: 'You are Banana.' },
      });
      await (await root.submit({ type: 'input', requestId: 'r1', content: 'Check Tuesday tasks.' }, mod.BACKGROUND_CONTEXT)).wait(mod.BACKGROUND_CONTEXT);
      await (await root.submit({ type: 'input', requestId: 'r2', content: 'Check Wednesday weather.' }, mod.BACKGROUND_CONTEXT)).wait(mod.BACKGROUND_CONTEXT);
      const callsBeforeCompact = modelCalls;
      const compactTaskId = await root.compact('Keep tasks', mod.BACKGROUND_CONTEXT);
      await harness.waitForTask(compactTaskId, mod.BACKGROUND_CONTEXT);
      await root.waitForIdle(mod.BACKGROUND_CONTEXT);
      // beforeCompact supplied { kind: 'summary', summary } directly -> 0 summarizer model calls!
      assert.equal(modelCalls, callsBeforeCompact);

      const entries = await root.entries({}, 50, undefined, mod.BACKGROUND_CONTEXT);
      const compacted = entries.items.find((e) => mod.CompactionEntry.is(e));
      assert.ok(compacted, 'Expected deterministic CompactionEntry');
      const compactText = JSON.stringify(compacted.model);
      assert.match(compactText, /## User Requests/);
      assert.match(compactText, /Keep tasks/);

      const after = await (await root.submit({ type: 'input', requestId: 'r3', content: 'Continue.' }, mod.BACKGROUND_CONTEXT)).wait(mod.BACKGROUND_CONTEXT);
      assert.equal(after.status, 'done');
      assert.equal(modelCalls, callsBeforeCompact + 1);
    } finally {
      await harness.close(mod.BACKGROUND_CONTEXT);
    }
  } finally {
    cleanup();
  }
});

test('createBananaContextExtension pruneOnRequest archives stale prior-turn tool results per request while keeping storage intact', async () => {
  const { mod, cleanup } = await loadDurableContextRuntime();
  try {
    const hugeEvents = Array.from({ length: 18 }, (_, i) => ({
      title: `December Meeting ${i + 1}`,
      date: `2026-12-${String((i % 28) + 1).padStart(2, '0')}`,
      start: '10:00',
      end: '11:00',
    }));
    const seenToolPayloadLengths: number[] = [];
    const seenTurn2PromptSnippets: string[] = [];

    const faux = mod.fauxProvider();
    faux.setResponses([
      // Turn 1: calls list_calendar_events -> returns large payload
      () => mod.fauxAssistantMessage([mod.fauxToolCall('list_calendar_events', { startDate: '2026-12-01' })], { stopReason: 'toolUse' }),
      (ctx) => {
        const last = ctx.messages.at(-1) as any;
        seenToolPayloadLengths.push(JSON.stringify(last.content).length);
        return mod.fauxAssistantMessage('Listed all December meetings.');
      },
      // Turn 2: asks another question -> beforeRequest archives Turn 1's large toolResult for the model request
      (ctx) => {
        const prevTool = ctx.messages.find((m: any) => m.role === 'toolResult') as any;
        seenToolPayloadLengths.push(JSON.stringify(prevTool.content).length);
        seenTurn2PromptSnippets.push(JSON.stringify(prevTool.content));
        return mod.fauxAssistantMessage('Answered Turn 2 cleanly.');
      },
    ]);

    const models = mod.createModels();
    models.setProvider(faux.provider);
    const registry = mod.createRegistry();
    registry.install(
      mod.createBananaContextExtension({
        pruneOnRequest: {
          contextWindowTokens: 450,
          pressureRatio: 0.45,
          targetRatio: 0.25,
        },
      }),
    );
    registry.install(
      mod.defineExtension({
        name: 'cal-tools',
        tools: [
          mod.defineTool({
            name: 'list_calendar_events',
            description: 'List events',
            parameters: mod.Type.Object({ startDate: mod.Type.String() }, { additionalProperties: false }),
            execute: async () => ({
              output: [{ type: 'text', text: JSON.stringify({ window: { start: '2026-12-01', end: '2026-12-31' }, totalCount: 18, items: hugeEvents }) }],
            }),
          }),
        ],
      }),
    );

    const harness = await mod.Harness.open(new mod.MemoryStorage(), { models, registry }, mod.BACKGROUND_CONTEXT);
    try {
      const root = await harness.root(mod.BACKGROUND_CONTEXT, {
        agent: { model: { provider: 'faux', modelId: 'faux-1' }, instructions: 'You are Banana.' },
      });

      const r1 = await (await root.submit({ type: 'input', requestId: 'pr-1', content: 'List my December events.' }, mod.BACKGROUND_CONTEXT)).wait(mod.BACKGROUND_CONTEXT);
      assert.equal(r1.status, 'done');

      const r2 = await (await root.submit({ type: 'input', requestId: 'pr-2', content: 'Say hi.' }, mod.BACKGROUND_CONTEXT)).wait(mod.BACKGROUND_CONTEXT);
      assert.equal(r2.status, 'done');

      assert.ok(seenToolPayloadLengths[1] < seenToolPayloadLengths[0], `Expected Turn 2 archived payload (${seenToolPayloadLengths[1]}) < Turn 1 (${seenToolPayloadLengths[0]})`);
      assert.match(seenTurn2PromptSnippets[0], /\[Archived ctx:/);

      // Durable transcript in storage keeps the original full tool result untouched.
      const stored = await root.entries({}, 50, undefined, mod.BACKGROUND_CONTEXT);
      const rawToolEntry = stored.items.find((e) => e.model?.some((m: any) => m.role === 'toolResult'));
      assert.ok(rawToolEntry);
      assert.doesNotMatch(JSON.stringify(rawToolEntry.model), /\[Archived ctx:/);
      assert.match(JSON.stringify(rawToolEntry.model), /December Meeting 18/);
    } finally {
      await harness.close(mod.BACKGROUND_CONTEXT);
    }
  } finally {
    cleanup();
  }
});
