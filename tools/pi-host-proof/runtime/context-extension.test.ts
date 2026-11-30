import assert from 'node:assert/strict';
import { existsSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';
import type { Message } from '@earendil-works/pi-ai';
import { build, type Plugin } from 'esbuild';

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
    `export { BACKGROUND_CONTEXT } from '@earendil-works/chord/context';
export { createModels } from '@earendil-works/pi-ai/models';
export { fauxAssistantMessage, fauxProvider } from '@earendil-works/pi-ai/providers/faux';
export { CompactionEntry, Harness, MemoryStorage, createRegistry } from '@earendil-works/pi-durable';
export { buildDeterministicCompactionSummary, createBananaContextExtension } from ${JSON.stringify(resolve(directory, 'context-extension.ts'))};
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
      BACKGROUND_CONTEXT: typeof import('@earendil-works/chord/context').BACKGROUND_CONTEXT;
      createModels: typeof import('@earendil-works/pi-ai/models').createModels;
      fauxAssistantMessage: typeof import('@earendil-works/pi-ai/providers/faux').fauxAssistantMessage;
      fauxProvider: typeof import('@earendil-works/pi-ai/providers/faux').fauxProvider;
      CompactionEntry: typeof import('@earendil-works/pi-durable').CompactionEntry;
      Harness: typeof import('@earendil-works/pi-durable').Harness;
      MemoryStorage: typeof import('@earendil-works/pi-durable').MemoryStorage;
      createRegistry: typeof import('@earendil-works/pi-durable').createRegistry;
      buildDeterministicCompactionSummary: typeof import('./context-extension.ts').buildDeterministicCompactionSummary;
      createBananaContextExtension: typeof import('./context-extension.ts').createBananaContextExtension;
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
