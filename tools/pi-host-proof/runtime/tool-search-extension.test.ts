import assert from 'node:assert/strict';
import { existsSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { build, type Plugin } from 'esbuild';
import type { Type as TypeboxType } from 'typebox';

async function loadToolSearchRuntime() {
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
  const workDir = mkdtempSync(resolve(tmpdir(), 'pi-tool-search-'));
  const entry = resolve(workDir, 'entry.ts');
  const outfile = resolve(workDir, 'bundle.mjs');
  writeFileSync(
    entry,
    `export { Type } from 'typebox';
export { BACKGROUND_CONTEXT } from '@earendil-works/chord/context';
export { createModels } from '@earendil-works/pi-ai/models';
export { getCurrentTools } from '@earendil-works/pi-ai/utils/transcript';
export { fauxAssistantMessage, fauxProvider, fauxToolCall } from '@earendil-works/pi-ai/providers/faux';
export { Harness, MemoryStorage, createRegistry, defineExtension, defineTool } from '@earendil-works/pi-durable';
export { createBananaContextExtension } from ${JSON.stringify(resolve(directory, 'context-extension.ts'))};
export { createBananaToolSearchExtension, resolveDeferredToolSet, TOOL_SEARCH_TOOL_NAME } from ${JSON.stringify(resolve(directory, 'tool-search-extension.ts'))};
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
      getCurrentTools: typeof import('@earendil-works/pi-ai/utils/transcript').getCurrentTools;
      fauxAssistantMessage: typeof import('@earendil-works/pi-ai/providers/faux').fauxAssistantMessage;
      fauxProvider: typeof import('@earendil-works/pi-ai/providers/faux').fauxProvider;
      fauxToolCall: typeof import('@earendil-works/pi-ai/providers/faux').fauxToolCall;
      Harness: typeof import('@earendil-works/pi-durable').Harness;
      MemoryStorage: typeof import('@earendil-works/pi-durable').MemoryStorage;
      createRegistry: typeof import('@earendil-works/pi-durable').createRegistry;
      defineExtension: typeof import('@earendil-works/pi-durable').defineExtension;
      defineTool: typeof import('@earendil-works/pi-durable').defineTool;
      createBananaContextExtension: typeof import('./context-extension.ts').createBananaContextExtension;
      createBananaToolSearchExtension: typeof import('./tool-search-extension.ts').createBananaToolSearchExtension;
      resolveDeferredToolSet: typeof import('./tool-search-extension.ts').resolveDeferredToolSet;
      TOOL_SEARCH_TOOL_NAME: typeof import('./tool-search-extension.ts').TOOL_SEARCH_TOOL_NAME;
    },
  };
}

test('createBananaToolSearchExtension defers secondary schemas, loads read_sleep_health via BM25, and preserves it past compaction', async () => {
  const { mod, cleanup } = await loadToolSearchRuntime();
  try {
    const deferred = mod.resolveDeferredToolSet(true);
    assert.equal(deferred.has('read_sleep_health'), true);
    assert.equal(deferred.has('list_calendar_events'), false);
    assert.equal(mod.resolveDeferredToolSet(false).size, 0);
    assert.deepEqual([...mod.resolveDeferredToolSet(['read_weather'])], ['read_weather']);

    const seenToolNamesPerRequest: string[][] = [];
    const seenToolSchemaCharsPerRequest: number[] = [];

    const coreCalendarTool = mod.defineTool({
      name: 'list_calendar_events',
      description: 'List calendar events.',
      parameters: mod.Type.Object({ startDate: mod.Type.Optional(mod.Type.String()) }, { additionalProperties: false }),
      execute: async () => ({ output: [{ type: 'text', text: '{"items":[]}' }] }),
    });
    const secondaryTools = [
      mod.defineTool({
        name: 'read_sleep_health',
        description: 'Read sleep duration, wake-ups, HRV, resting heart rate, recovery, steps, and body metrics from Apple Health sync.',
        parameters: mod.Type.Object({ period: mod.Type.Optional(mod.Type.String({ description: 'last_night, this_week, or last_14_days.' })), focus: mod.Type.Optional(mod.Type.String()) }, { additionalProperties: false }),
        deferred: true,
        execute: async () => ({ output: [{ type: 'text', text: '{"latest":{"asleepHours":7.4,"hrvMs":68}}' }] }),
      }),
      mod.defineTool({
        name: 'read_workouts',
        description: 'Read workouts synced from Apple Health with duration, distance, calories, and heart rate aggregates.',
        parameters: mod.Type.Object({ period: mod.Type.Optional(mod.Type.String()), activity: mod.Type.Optional(mod.Type.String()) }, { additionalProperties: false }),
        deferred: true,
        execute: async () => ({ output: [{ type: 'text', text: '{"workouts":[]}' }] }),
      }),
      mod.defineTool({
        name: 'read_podcasts',
        description: 'Read subscribed podcasts, latest episodes, playback progress, and transcript availability.',
        parameters: mod.Type.Object({ query: mod.Type.Optional(mod.Type.String()), filter: mod.Type.Optional(mod.Type.String()) }, { additionalProperties: false }),
        deferred: true,
        execute: async () => ({ output: [{ type: 'text', text: '{"shows":[]}' }] }),
      }),
    ];

    const fullSchemaChars = JSON.stringify(
      [coreCalendarTool, ...secondaryTools].map((t) => ({ name: t.name, description: t.description, parameters: t.parameters })),
    ).length;

    const faux = mod.fauxProvider();
    faux.setResponses([
      // 1. Initial turn: deferred tools hidden -> calls tool_search
      (ctx) => {
        const offered = mod.getCurrentTools(ctx.messages as any);
        seenToolNamesPerRequest.push(offered.map((t) => t.name));
        seenToolSchemaCharsPerRequest.push(JSON.stringify(offered).length);
        return mod.fauxAssistantMessage([mod.fauxToolCall(mod.TOOL_SEARCH_TOOL_NAME, { query: 'sleep HRV recovery' })], { stopReason: 'toolUse' });
      },
      // 2. Next request: read_sleep_health now offered -> model calls it
      (ctx) => {
        const offered = mod.getCurrentTools(ctx.messages as any);
        seenToolNamesPerRequest.push(offered.map((t) => t.name));
        return mod.fauxAssistantMessage([mod.fauxToolCall('read_sleep_health', { period: 'last_night' })], { stopReason: 'toolUse' });
      },
      // 3. Final reply for turn 1
      () => mod.fauxAssistantMessage('Sleep was 7.4 hours with 68 ms HRV.'),
      // 4. Turn 2 after compaction: read_sleep_health stays offered!
      (ctx) => {
        const offered = mod.getCurrentTools(ctx.messages as any);
        seenToolNamesPerRequest.push(offered.map((t) => t.name));
        return mod.fauxAssistantMessage('Read_sleep_health is still available.');
      },
    ]);

    const models = mod.createModels();
    models.setProvider(faux.provider);
    const registry = mod.createRegistry();
    registry.install(mod.createBananaContextExtension());
    registry.install(mod.createBananaToolSearchExtension());
    registry.install(
      mod.defineExtension({
        name: 'deferred-test-tools',
        tools: [coreCalendarTool, ...secondaryTools],
      }),
    );

    const harness = await mod.Harness.open(
      new mod.MemoryStorage(),
      { models, registry, settings: { compaction: { reserveTokens: 20, keepRecentTokens: 1, backgroundTokens: 0 } } },
      mod.BACKGROUND_CONTEXT,
    );
    try {
      const root = await harness.root(mod.BACKGROUND_CONTEXT, {
        agent: { model: { provider: 'faux', modelId: 'faux-1' }, instructions: 'You are Banana.' },
      });

      const r1 = await (await root.submit({ type: 'input', requestId: 'ts-1', content: 'How was my sleep and HRV?' }, mod.BACKGROUND_CONTEXT)).wait(mod.BACKGROUND_CONTEXT);
      assert.equal(r1.status, 'done');
      assert.deepEqual(seenToolNamesPerRequest[0], [mod.TOOL_SEARCH_TOOL_NAME, 'list_calendar_events']);
      assert.ok(seenToolSchemaCharsPerRequest[0] < fullSchemaChars, `Expected deferred schemas (${seenToolSchemaCharsPerRequest[0]}) < full (${fullSchemaChars})`);
      assert.equal(seenToolNamesPerRequest[1].includes('read_sleep_health'), true);
      assert.equal(seenToolNamesPerRequest[1].includes('read_podcasts'), false);

      const compactId = await root.compact('Keep loaded tools', mod.BACKGROUND_CONTEXT);
      await harness.waitForTask(compactId, mod.BACKGROUND_CONTEXT);
      await root.waitForIdle(mod.BACKGROUND_CONTEXT);

      const r2 = await (await root.submit({ type: 'input', requestId: 'ts-2', content: 'Check sleep again.' }, mod.BACKGROUND_CONTEXT)).wait(mod.BACKGROUND_CONTEXT);
      assert.equal(r2.status, 'done');
      assert.equal(seenToolNamesPerRequest[2].includes('read_sleep_health'), true);
    } finally {
      await harness.close(mod.BACKGROUND_CONTEXT);
    }
  } finally {
    cleanup();
  }
});
