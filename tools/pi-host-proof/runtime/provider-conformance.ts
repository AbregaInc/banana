import { BACKGROUND_CONTEXT } from '@earendil-works/chord/context';
import type { Context as PiContext, TextContent, ThinkingContent, ToolCall } from '@earendil-works/pi-ai';
import { createModels } from '@earendil-works/pi-ai/models';
import { normalizeContext } from '@earendil-works/pi-ai/utils/transcript';
import { Harness, MemoryStorage, ProviderDoc, createRegistry, defineExtension, defineTool } from '@earendil-works/pi-durable';
import { SqliteStorage } from '@earendil-works/pi-durable/storage/sqlite';
import { expect } from 'chai';
import { Type } from 'typebox';
import { appleFoundationProvider, appleRequest, requestNativeGeneration, type NativeRequestOptions } from './apple-provider.ts';
import { NativeDatabase } from './database.ts';
import { macLocalProvider } from './local-provider.ts';
import { conversationPeerAllowed, grantFreshConversation, keepEvidenceOnDevice, peerAllowed } from './peer-inference.ts';
import type { NativeGenerateFn, NativeModelRequest } from './types.ts';

interface CheckResult {
  name: string;
  passed: boolean;
  error?: string;
  stack?: string;
}

export async function runProviderConformance() {
  const results: CheckResult[] = [];
  const check = async (name: string, run: () => unknown | Promise<unknown>) => {
    try {
      await run();
      results.push({ name, passed: true });
    } catch (error) {
      results.push({ name, passed: false, error: String(error), stack: error instanceof Error ? error.stack : undefined });
    }
    nativeLog(`${results.at(-1)!.passed ? 'PASS' : 'FAIL'} ${name}`);
  };
  const setup = (generate: NativeGenerateFn) => {
    const models = createModels();
    models.setProvider(appleFoundationProvider({ generate }));
    return {
      models,
      stream: (context: PiContext, options?: NativeRequestOptions) =>
        models.streamSimple(models.getModel('apple-foundation', 'on-device')!, context, options as Parameters<typeof models.streamSimple>[2]),
    };
  };
  const input: PiContext = { messages: [{ role: 'user', content: 'hello', timestamp: 1 }] };
  await check('local provider preserves reasoning and has a distinct durable model identity', async () => {
    const models = createModels();
    models.setProvider(
      macLocalProvider({ modelId: 'test-local', name: 'Test local', contextWindow: 32768, maxTokens: 8192 }, async (request) => {
        expect(request.backend).to.equal('mac-local');
        expect(request.modelId).to.equal('test-local');
        expect(request.reasoning).to.equal('medium');
        expect(request.maxTokens).to.equal(8192);
        const first = request.messages[0];
        expect(first.role === 'assistant' ? first.content[0] : undefined).to.deep.equal({ type: 'thinking', thinking: 'Earlier reasoning' });
        return { content: [{ type: 'thinking', thinking: 'Local reasoning' }, { type: 'text', text: 'Answer' }] };
      }),
    );
    const events = models.streamSimple(
      models.getModel('mac-local', 'test-local')!,
      {
        messages: [
          {
            role: 'assistant',
            content: [{ type: 'thinking', thinking: 'Earlier reasoning' }, { type: 'text', text: 'Earlier answer' }],
            api: 'banana-mac-local',
            provider: 'mac-local',
            model: 'test-local',
            stopReason: 'stop',
            usage: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, totalTokens: 0, cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, total: 0 } },
            timestamp: 1,
          },
          ...input.messages,
        ],
      },
      { reasoning: 'medium' },
    );
    const types: string[] = [];
    for await (const event of events) types.push(event.type);
    expect(types).to.deep.equal(['start', 'thinking_start', 'thinking_delta', 'thinking_end', 'text_start', 'text_delta', 'text_end', 'done']);
    const result = await events.result();
    expect(result.provider).to.equal('mac-local');
    expect(result.model).to.equal('test-local');
    expect((result.content[0] as ThinkingContent).thinking).to.equal('Local reasoning');
  });
  await check('paired generation requires persisted authorization for the actual session and recipient', async () => {
    const ctx = BACKGROUND_CONTEXT;
    const storage = () => SqliteStorage.open(new NativeDatabase());
    const models = createModels();
    const peer = 'fixture-peer';
    let owner: Harness | undefined;
    const sent: NativeModelRequest[] = [];
    models.setProvider(
      macLocalProvider(
        { modelId: 'paired', name: 'Paired fixture', contextWindow: 8192, maxTokens: 1024 },
        async (request) => {
          sent.push(request);
          return { content: [{ type: 'text', text: 'Fixture answer' }] };
        },
        async (id) => ((await peerAllowed(owner, id, peer, ctx)) ? peer : undefined),
      ),
    );
    owner = await Harness.open(await storage(), { models, registry: createRegistry() }, ctx);
    try {
      const root = await owner.root(ctx);
      const conversation = await owner.createConversation({ ownership: { kind: 'ownerless' } }, ctx);
      await grantFreshConversation(owner, conversation.id, peer, ctx);
      const id = (await owner.snapshot(ProviderDoc, conversation.id, ctx))!.sessionId;
      expect(await conversationPeerAllowed(owner, root.id, peer, ctx)).to.equal(false);
      expect(await peerAllowed(owner, id, 'another-peer', ctx)).to.equal(false);
      const model = models.getModel('mac-local', 'paired')!;
      // Compaction/recovery can contain sensitive information with no remaining mail tool call.
      const history: PiContext = {
        messages: [
          {
            role: 'assistant',
            content: [{ type: 'text', text: 'Synthetic summary of a private excerpt' }],
            api: 'banana-mac-local',
            provider: 'mac-local',
            model: 'paired',
            stopReason: 'stop',
            usage: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, totalTokens: 0, cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, total: 0 } },
            timestamp: 1,
          },
          { role: 'user', content: 'What did that mean?', timestamp: 1 },
        ],
      };
      const run = async (sessionId: string) => {
        sent.length = 0;
        const result = await models.streamSimple(model, history, { sessionId }).result();
        expect(result.stopReason).to.equal('stop');
        expect(sent.length).to.be.greaterThan(0);
        return sent.map((request) => request.pairedRecipient);
      };
      expect(await run('legacy-session')).to.deep.equal([undefined]);
      expect(await run(id)).to.deep.equal([peer]);
      await keepEvidenceOnDevice(owner, conversation.id, ctx);
      expect(await run(id)).to.deep.equal([undefined]);
      // Reopening reads the durable grant, and retrying new-conversation setup cannot undo revocation.
      await owner.close(ctx);
      owner = await Harness.open(await storage(), { models, registry: createRegistry() }, ctx);
      await grantFreshConversation(owner, conversation.id, peer, ctx);
      expect(await run(id)).to.deep.equal([undefined]);
    } finally {
      await owner.close(ctx);
    }
  });
  await check('Apple resumes visible history from the Mac without private model reasoning', () => {
    const note: ToolCall = { type: 'toolCall', id: 'example', name: 'list_notes', arguments: {} };
    const blocks = [{ type: 'thinking', thinking: 'Mac-only reasoning' }, { type: 'text', text: 'Previous answer' }, note];
    const request = appleRequest({ messages: [{ role: 'assistant', provider: 'mac-local', content: blocks }] });
    const first = request.messages[0];
    expect(first.role === 'assistant' ? first.content : undefined).to.deep.equal(blocks.slice(1));
    expect(blocks).to.have.length(3);
  });
  await check('public provider emits a valid text event sequence', async () => {
    const { stream } = setup(async () => ({ content: [{ type: 'text', text: 'Local hello 🍌' }] }));
    const events = stream(input);
    const types: string[] = [];
    for await (const event of events) types.push(event.type);
    expect(types).to.deep.equal(['start', 'text_start', 'text_delta', 'text_end', 'done']);
    const result = await events.result();
    expect((result.content[0] as TextContent).text).to.equal('Local hello 🍌');
    expect(result.stopReason).to.equal('stop');
  });
  await check('Pi executes extension tools only after provider returns intent', async () => {
    let calls = 0;
    let generations = 0;
    const { models } = setup(async (request) => {
      if (++generations === 1) {
        expect(calls).to.equal(0);
        expect(request.tools.map((tool) => tool.name)).to.include('banana_probe');
        return { content: [{ type: 'toolCall', id: 'native-intent-1', name: 'banana_probe', arguments: { value: 21 } }] };
      }
      expect(calls).to.equal(1);
      expect(request.messages.some((message) => message.role === 'toolResult' && message.toolCallId === 'native-intent-1' && message.text === '42')).to.equal(true);
      return { content: [{ type: 'text', text: '42' }] };
    });
    const registry = createRegistry();
    registry.install(
      defineExtension({
        name: 'test-apple-extension',
        tools: [
          defineTool({
            name: 'banana_probe',
            description: 'Double a number.',
            parameters: Type.Object({ value: Type.Number() }),
            execute: async ({ value }) => {
              calls++;
              return { output: [{ type: 'text', text: String(value * 2) }] };
            },
          }),
        ],
      }),
    );
    const harness = await Harness.open(new MemoryStorage(), { models, registry }, BACKGROUND_CONTEXT);
    try {
      const root = await harness.root(BACKGROUND_CONTEXT, { agent: { model: { provider: 'apple-foundation', modelId: 'on-device' } } });
      const request = { type: 'input' as const, content: 'Double 21', requestId: 'provider-contract' };
      const submission = await root.submit(request, BACKGROUND_CONTEXT);
      expect((await submission.wait(BACKGROUND_CONTEXT)).status).to.equal('done');
      expect((await root.submit(request, BACKGROUND_CONTEXT)).id).to.equal(submission.id);
      expect(calls).to.equal(1);
      expect(generations).to.equal(2);
    } finally {
      await harness.close(BACKGROUND_CONTEXT);
    }
  });
  await check('upstream system/tool replay preserves updates and removes revoked tools', () => {
    const request = appleRequest({
      messages: [
        { role: 'system', content: 'base', sections: { rules: 'old' }, toolsAdded: [{ name: 'old' }] },
        { role: 'system', content: 'extra', sections: { rules: 'new' }, toolsRemoved: [{ name: 'old' }], toolsAdded: [{ name: 'new' }] },
        { role: 'user', content: 'hello' },
      ],
    });
    expect(request.instructions).to.equal('base\n\nextra\n\nnew');
    expect(request.tools.map((tool) => tool.name)).to.deep.equal(['new']);
    expect(request.messages).to.deep.equal([{ role: 'user', text: 'hello' }]);
  });
  await check('unsupported images fail before native inference', async () => {
    let called = false;
    const { stream } = setup(async () => {
      called = true;
      return { content: [] };
    });
    const result = await stream({ messages: [{ role: 'user', content: [{ type: 'image', data: '', mimeType: 'image/png' }], timestamp: 1 }] }).result();
    expect(result.stopReason).to.equal('error');
    expect(called).to.equal(false);
  });
  await check('invalid generation options fail before native inference', async () => {
    let called = false;
    const { stream } = setup(async () => {
      called = true;
      return { content: [] };
    });
    for (const options of [{ maxTokens: 0 }, { maxTokens: 1.5 }, { temperature: NaN }, { reasoning: 'high' }, { deferred: true }]) {
      expect((await stream(input, options).result()).stopReason).to.equal('error');
    }
    expect(called).to.equal(false);
  });
  await check('toolChoice none removes tools and rejects unexpected native tool calls', async () => {
    const { stream } = setup(async (request) => {
      expect(request.tools).to.deep.equal([]);
      return { content: [{ type: 'toolCall', id: 'forbidden', name: 'known', arguments: {} }] };
    });
    const result = await stream({ ...input, tools: [{ name: 'known', description: '', parameters: Type.Object({}) }] }, { toolChoice: 'none' }).result();
    expect(result.stopReason).to.equal('error');
  });
  await check('native model errors are terminal provider errors', async () => {
    const { stream } = setup(async () => {
      throw new Error('model unavailable probe');
    });
    const events = stream(input);
    const types: string[] = [];
    for await (const event of events) types.push(event.type);
    expect(types).to.deep.equal(['error']);
    expect((await events.result()).errorMessage).to.include('model unavailable probe');
  });
  await check('unknown tool names and duplicate call IDs fail closed', async () => {
    for (const content of [
      [{ type: 'toolCall' as const, id: 'a', name: 'unknown', arguments: {} }],
      [1, 2].map(() => ({ type: 'toolCall' as const, id: 'same', name: 'known', arguments: {} })),
    ]) {
      const { stream } = setup(async () => ({ content }));
      expect((await stream({ ...input, tools: [{ name: 'known', description: '', parameters: Type.Object({}) }] }).result()).stopReason).to.equal('error');
    }
  });
  await check('pre-aborted requests never enter native generation', async () => {
    let calls = 0;
    const { stream } = setup(async () => {
      calls++;
      return { content: [] };
    });
    const result = await stream(input, { signal: AbortSignal.abort('cancelled') }).result();
    // Upstream Models maps cancellation during auth setup to an error event.
    // The provider itself must retain its aborted classification.
    expect(result.stopReason).to.equal('error');
    const provider = appleFoundationProvider({
      generate: async () => {
        calls++;
        return { content: [] };
      },
    });
    const direct = await provider.streamSimple(provider.getModels()[0], normalizeContext(input), { signal: AbortSignal.abort('cancelled') }).result();
    expect(direct.stopReason).to.equal('aborted');
    expect(calls).to.equal(0);
  });
  await check('RPC cancellation cancels native work and ignores a late callback', async () => {
    const originalStart = nativeModelStart;
    const originalCancel = nativeModelCancel;
    let callback: ((raw: string) => void) | undefined;
    let cancelled: number | undefined;
    try {
      globalThis.nativeModelStart = (_: string, complete: (raw: string) => void) => {
        callback = complete;
        return 71;
      };
      globalThis.nativeModelCancel = (id: number) => {
        cancelled = id;
      };
      const controller = new AbortController();
      const promise = requestNativeGeneration({}, controller.signal);
      controller.abort(0);
      let rejected = false;
      try {
        await promise;
      } catch (reason) {
        rejected = true;
        expect(reason).to.equal(0);
      }
      expect(rejected).to.equal(true);
      expect(cancelled).to.equal(71);
      callback?.(JSON.stringify({ ok: true, value: { content: [] } }));
    } finally {
      globalThis.nativeModelStart = originalStart;
      globalThis.nativeModelCancel = originalCancel;
    }
  });
  await check('native schema translation accepts supported types and rejects lossy mappings', () => {
    const valid = Type.Object({ n: Type.Number(), list: Type.Array(Type.String()), enabled: Type.Optional(Type.Boolean()) }, { additionalProperties: false });
    expect((JSON.parse(nativeModelValidateSchema(JSON.stringify(valid))) as { ok: boolean }).ok).to.equal(true);
    for (const invalid of [
      { type: 'string', pattern: '^x$' },
      { anyOf: [{ type: 'string' }, { type: 'number' }] },
      { type: 'object', properties: {}, additionalProperties: true },
      { type: 'number', minimum: 3 },
      { type: 'object', properties: {}, required: 'invalid' },
    ]) {
      expect((JSON.parse(nativeModelValidateSchema(JSON.stringify(invalid))) as { ok: boolean }).ok).to.equal(false);
    }
  });
  const failed = results.filter((result) => !result.passed);
  return { mode: nativeMode, passed: failed.length === 0, total: results.length, failed, results, availability: JSON.parse(nativeModelStatus()) };
}
