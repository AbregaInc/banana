import assert from 'node:assert/strict';
import { existsSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { build, type Plugin } from 'esbuild';

async function loadSyncRuntime() {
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
  const workDir = mkdtempSync(resolve(tmpdir(), 'pi-sync-test-'));
  const entry = resolve(workDir, 'entry.ts');
  const outfile = resolve(workDir, 'bundle.mjs');
  writeFileSync(
    entry,
    `export { BACKGROUND_CONTEXT } from '@earendil-works/chord/context';
export { createModels } from '@earendil-works/pi-ai/models';
export { AssistantEntry, Harness, MemoryStorage, UserEntry, createRegistry } from '@earendil-works/pi-durable';
export {
  exportSyncedConversations,
  importSyncedConversations,
  isConversationTombstoned,
  tombstoneConversation,
  SyncMetaDoc,
} from ${JSON.stringify(resolve(directory, 'conversation-sync.ts'))};
export {
  conversationPeerAllowed,
  grantFreshConversation,
  isConversationLockedLocal,
  keepEvidenceOnDevice,
  pinConversationOnDevice,
  upgradeConversationPeer,
} from ${JSON.stringify(resolve(directory, 'peer-inference.ts'))};
export { branchReply } from ${JSON.stringify(resolve(directory, 'reply-branch.ts'))};
export { WorkspaceDoc } from ${JSON.stringify(resolve(directory, 'workspace.ts'))};
export { NutritionDoc } from ${JSON.stringify(resolve(directory, 'nutrition.ts'))};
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
    runtime: (await import(pathToFileURL(outfile).href)) as {
      BACKGROUND_CONTEXT: any;
      createModels: any;
      AssistantEntry: any;
      Harness: any;
      MemoryStorage: any;
      UserEntry: any;
      createRegistry: any;
      exportSyncedConversations: typeof import('./conversation-sync.ts').exportSyncedConversations;
      importSyncedConversations: typeof import('./conversation-sync.ts').importSyncedConversations;
      isConversationTombstoned: typeof import('./conversation-sync.ts').isConversationTombstoned;
      tombstoneConversation: typeof import('./conversation-sync.ts').tombstoneConversation;
      SyncMetaDoc: typeof import('./conversation-sync.ts').SyncMetaDoc;
      conversationPeerAllowed: typeof import('./peer-inference.ts').conversationPeerAllowed;
      grantFreshConversation: typeof import('./peer-inference.ts').grantFreshConversation;
      isConversationLockedLocal: typeof import('./peer-inference.ts').isConversationLockedLocal;
      keepEvidenceOnDevice: typeof import('./peer-inference.ts').keepEvidenceOnDevice;
      pinConversationOnDevice: typeof import('./peer-inference.ts').pinConversationOnDevice;
      upgradeConversationPeer: typeof import('./peer-inference.ts').upgradeConversationPeer;
      branchReply: typeof import('./reply-branch.ts').branchReply;
      WorkspaceDoc: typeof import('./workspace.ts').WorkspaceDoc;
      NutritionDoc: typeof import('./nutrition.ts').NutritionDoc;
    },
  };
}

const agentConfig = {
  model: { provider: 'apple-foundation', modelId: 'on-device' },
  thinkingLevel: 'off' as const,
  instructions: 'Assistant',
};

function assistantModelMsg(text: string, timestamp: number, thinking?: string) {
  return {
    role: 'assistant' as const,
    content: [
      ...(thinking ? [{ type: 'thinking' as const, thinking }] : []),
      { type: 'text' as const, text },
      { type: 'toolCall' as const, id: 'tc1', name: 'day_plan', arguments: {} },
    ],
    api: 'banana',
    provider: 'mac-local',
    model: 'gemma',
    stopReason: 'stop' as const,
    usage: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, totalTokens: 0, cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, total: 0 } },
    timestamp,
  };
}

test('branching uses the completed answer boundary, preserves both histories and retires live action state', async () => {
  const { runtime, cleanup } = await loadSyncRuntime();
  const ctx = runtime.BACKGROUND_CONTEXT;
  const harness = await runtime.Harness.open(new runtime.MemoryStorage(), { models: runtime.createModels(), registry: runtime.createRegistry() }, ctx);
  try {
    const original = await harness.root(ctx, { agent: agentConfig });
    const sibling = await harness.createConversation({ ownership: { kind: 'ownerless' }, agent: agentConfig }, ctx);
    const answer = (text: string, timestamp: number) => ({ ...assistantModelMsg(text, timestamp), content: [{ type: 'text', text }] });
    const [first, chosen, later, intermediate, foreign] = await harness.commit(async (tx: any) => {
      const first = await tx.appendEntry(original.id, { kind: runtime.UserEntry.kind, model: [{ role: 'user', content: 'When is my appointment?', timestamp: 1 }] });
      const chosen = await tx.appendEntry(original.id, { kind: runtime.AssistantEntry.kind, model: [answer('Tomorrow at 3.', 2)] });
      const later = await tx.appendEntry(original.id, { kind: runtime.AssistantEntry.kind, model: [answer('It was moved to 4.', 3)] });
      const intermediate = await tx.appendEntry(original.id, { kind: runtime.AssistantEntry.kind, model: [assistantModelMsg('Checking…', 4)] });
      const foreign = await tx.appendEntry(sibling.id, { kind: runtime.AssistantEntry.kind, model: [answer('A different chat', 5)] });
      (await tx.doc(runtime.WorkspaceDoc, original.id)).action = { id: 'pending' };
      (await tx.doc(runtime.NutritionDoc, original.id)).surface = { id: 'current' };
      return [first, chosen, later, intermediate, foreign];
    }, ctx);
    await runtime.grantFreshConversation(harness, original.id, 'desktop', ctx);
    const grantedBranch = await runtime.branchReply(harness, original, `${chosen.id}:0`, ctx);
    assert.equal(await runtime.conversationPeerAllowed(harness, grantedBranch.id, 'desktop', ctx), true);
    await runtime.pinConversationOnDevice(harness, original.id, ctx);
    const branch = await runtime.branchReply(harness, original, `${chosen.id}:0`, ctx);
    assert.equal(await runtime.isConversationLockedLocal(harness, branch.id, ctx), true);
    assert.equal(await runtime.conversationPeerAllowed(harness, branch.id, 'desktop', ctx), false);
    assert.deepEqual((await branch.entries({ order: 'ascending' }, 10, undefined, ctx)).items.map((entry: any) => entry.id), [first.id, chosen.id]);
    assert.deepEqual((await original.entries({ order: 'ascending' }, 10, undefined, ctx)).items.map((entry: any) => entry.id), [first.id, chosen.id, later.id, intermediate.id]);
    assert.equal((await harness.snapshot(runtime.WorkspaceDoc, original.id, ctx))?.action?.id, 'pending');
    assert.equal((await harness.snapshot(runtime.NutritionDoc, original.id, ctx))?.surface?.id, 'current');
    assert.ok(!(await harness.snapshot(runtime.WorkspaceDoc, branch.id, ctx))?.action);
    assert.ok(!(await harness.snapshot(runtime.NutritionDoc, branch.id, ctx))?.surface);

    const nested = await runtime.branchReply(harness, branch, `${chosen.id}:0`, ctx);
    assert.notEqual(nested.id, branch.id);
    for (const invalid of [`${first.id}:0`, `${intermediate.id}:0`, `${foreign.id}:0`, `${chosen.id}:1`]) {
      await assert.rejects(runtime.branchReply(harness, original, invalid, ctx));
    }
    const exported = await runtime.exportSyncedConversations(harness, 'device', ctx);
    assert.ok(exported.some((item) => item.messages.some((message) => message.text === 'It was moved to 4.')));
    assert.ok(exported.some((item) => item.messages.map((message) => message.text).join('|') === 'When is my appointment?|Tomorrow at 3.'));
    assert.equal(new Set(exported.map((item) => item.syncId)).size, exported.length);
  } finally {
    await harness.close(ctx);
    cleanup();
  }
});

test('conversation sync exports text-only turns, round-trips idempotently, merges concurrent turns, and respects tombstones', async () => {
  const { runtime, cleanup } = await loadSyncRuntime();
  try {
    const ctx = runtime.BACKGROUND_CONTEXT;
    const phone = await runtime.Harness.open(new runtime.MemoryStorage(), { models: runtime.createModels(), registry: runtime.createRegistry() }, ctx);
    const mac = await runtime.Harness.open(new runtime.MemoryStorage(), { models: runtime.createModels(), registry: runtime.createRegistry() }, ctx);
    try {
      const phoneRoot = await phone.root(ctx, { agent: agentConfig });
      assert.deepEqual(await runtime.exportSyncedConversations(phone, 'phone-1', ctx), []);

      const conv = await phone.createConversation({ ownership: { kind: 'ownerless' }, agent: agentConfig }, ctx);
      await phone.commit(async (tx: any) => {
        await tx.appendEntry(conv.id, { kind: runtime.UserEntry.kind, model: [{ role: 'user', content: 'Plan tomorrow', timestamp: 100 }] });
        await tx.appendEntry(conv.id, { kind: runtime.AssistantEntry.kind, model: [assistantModelMsg('You have 2 meetings tomorrow.', 200, 'PRIVATE_THINKING')] });
      }, ctx);

      const exportedFromPhone = await runtime.exportSyncedConversations(phone, 'phone-1', ctx);
      assert.equal(exportedFromPhone.length, 1);
      const syncId = exportedFromPhone[0]!.syncId;
      assert.ok(syncId.length > 0);
      assert.equal(exportedFromPhone[0]!.title, 'Plan tomorrow');
      assert.equal(exportedFromPhone[0]!.messages.length, 2);
      assert.equal(exportedFromPhone[0]!.messages[1]!.text, 'You have 2 meetings tomorrow.');
      assert.equal(JSON.stringify(exportedFromPhone).includes('PRIVATE_THINKING'), false);

      const macImport1 = await runtime.importSyncedConversations(mac, exportedFromPhone, 'mac-1', 'mac-peer', agentConfig, ctx);
      assert.equal(macImport1.importedCount, 2);
      const macImport2 = await runtime.importSyncedConversations(mac, exportedFromPhone, 'mac-1', 'mac-peer', agentConfig, ctx);
      assert.equal(macImport2.importedCount, 0);

      const exportedOnMac = await runtime.exportSyncedConversations(mac, 'mac-1', ctx);
      assert.equal(exportedOnMac.length, 1);
      const phoneRoundTrip = await runtime.importSyncedConversations(phone, exportedOnMac, 'phone-1', null, agentConfig, ctx);
      assert.equal(phoneRoundTrip.importedCount, 0);

      const macCat = await mac.commit((tx: any) => tx.scanConversations({ order: 'descending' }, 20), ctx);
      const macConvId = macCat.items.find((c: any) => !c.owner)!.id;
      await mac.commit(async (tx: any) => {
        await tx.appendEntry(macConvId, { kind: runtime.UserEntry.kind, model: [{ role: 'user', content: 'Mac follow-up', timestamp: 300 }] });
      }, ctx);
      await phone.commit(async (tx: any) => {
        await tx.appendEntry(conv.id, { kind: runtime.UserEntry.kind, model: [{ role: 'user', content: 'Phone offline question', timestamp: 350 }] });
      }, ctx);

      const macDelta = await runtime.exportSyncedConversations(mac, 'mac-1', ctx);
      const phoneDelta = await runtime.exportSyncedConversations(phone, 'phone-1', ctx);
      const pMerged = await runtime.importSyncedConversations(phone, macDelta, 'phone-1', null, agentConfig, ctx);
      const mMerged = await runtime.importSyncedConversations(mac, phoneDelta, 'mac-1', 'mac-peer', agentConfig, ctx);
      assert.equal(pMerged.importedCount, 1);
      assert.equal(mMerged.importedCount, 1);

      const finalPhone = await runtime.exportSyncedConversations(phone, 'phone-1', ctx);
      assert.equal(finalPhone[0]!.messages.length, 4);
      assert.deepEqual(
        finalPhone[0]!.messages.map((m) => m.text),
        ['Plan tomorrow', 'You have 2 meetings tomorrow.', 'Mac follow-up', 'Phone offline question'],
      );

      const stalePhoneSnapshot = await runtime.exportSyncedConversations(phone, 'phone-1', ctx);
      await runtime.tombstoneConversation(mac, macConvId, 1000, ctx);
      const macTombstoneExport = await runtime.exportSyncedConversations(mac, 'mac-1', ctx);
      assert.equal(macTombstoneExport[0]!.deletedAt, 1000);
      assert.equal(await runtime.isConversationTombstoned(mac, macConvId, ctx), true);
      const tryResurrect = await runtime.importSyncedConversations(mac, stalePhoneSnapshot, 'mac-1', 'mac-peer', agentConfig, ctx);
      assert.equal(tryResurrect.importedCount, 0);
      assert.equal(await runtime.isConversationTombstoned(mac, macConvId, ctx), true);

      const phoneDel = await runtime.importSyncedConversations(phone, macTombstoneExport, 'phone-1', null, agentConfig, ctx);
      assert.equal(phoneDel.tombstonedCount, 1);
      assert.equal(await runtime.isConversationTombstoned(phone, conv.id, ctx), true);
      assert.ok(phoneRoot.id > 0);
    } finally {
      await phone.close(ctx);
      await mac.close(ctx);
    }
  } finally {
    cleanup();
  }
});

test('exportSyncedConversations bounds message count and byte size, and import skips busy conversations', async () => {
  const { runtime, cleanup } = await loadSyncRuntime();
  try {
    const ctx = runtime.BACKGROUND_CONTEXT;
    const h1 = await runtime.Harness.open(new runtime.MemoryStorage(), { models: runtime.createModels(), registry: runtime.createRegistry() }, ctx);
    const h2 = await runtime.Harness.open(new runtime.MemoryStorage(), { models: runtime.createModels(), registry: runtime.createRegistry() }, ctx);
    try {
      const c1 = await h1.createConversation({ ownership: { kind: 'ownerless' }, agent: agentConfig }, ctx);
      await h1.commit(async (tx: any) => {
        for (let i = 1; i <= 10; i++) {
          await tx.appendEntry(c1.id, { kind: runtime.UserEntry.kind, model: [{ role: 'user', content: `msg-${i}-` + 'x'.repeat(80), timestamp: i * 10 }] });
        }
      }, ctx);
      const bounded = await runtime.exportSyncedConversations(h1, 'd1', ctx, { maxMessagesPerConversation: 3, maxBytesPerConversation: 500 });
      assert.equal(bounded.length, 1);
      assert.equal(bounded[0]!.messages.length, 3);
      assert.ok(bounded[0]!.messages[0]!.text.startsWith('msg-8-'));

      await runtime.importSyncedConversations(h2, bounded, 'd2', null, agentConfig, ctx);
      const h2Cat = await h2.commit((tx: any) => tx.scanConversations({ order: 'descending' }, 10), ctx);
      const h2ConvId = h2Cat.items[0]!.id;
      const h2Conv = await h2.conversation(h2ConvId, ctx);
      await h2Conv.submit({ type: 'input', content: 'Still running', requestId: 'busy-req', whenBusy: 'reject' }, ctx);
      const newIncoming = [
        {
          syncId: bounded[0]!.syncId,
          title: bounded[0]!.title,
          updatedAt: 9999,
          deletedAt: null,
          messages: [{ id: 'd1:999', role: 'user', text: 'Should wait while busy', timestamp: 9999 }],
        },
      ];
      const busyRes = await runtime.importSyncedConversations(h2, newIncoming, 'd2', null, agentConfig, ctx);
      assert.equal(busyRes.importedCount, 0);
    } finally {
      await h1.close(ctx);
      await h2.close(ctx);
    }
  } finally {
    cleanup();
  }
});

test('peer-inference upgrade respects explicit pinConversationOnDevice and force upgrade', async () => {
  const { runtime, cleanup } = await loadSyncRuntime();
  try {
    const ctx = runtime.BACKGROUND_CONTEXT;
    const h = await runtime.Harness.open(new runtime.MemoryStorage(), { models: runtime.createModels(), registry: runtime.createRegistry() }, ctx);
    try {
      const root = await h.root(ctx, { agent: agentConfig });
      assert.equal(await runtime.conversationPeerAllowed(h, root.id, 'mac-1', ctx), false);

      assert.equal(await runtime.upgradeConversationPeer(h, root.id, 'mac-1', ctx), true);
      assert.equal(await runtime.conversationPeerAllowed(h, root.id, 'mac-1', ctx), true);

      await runtime.pinConversationOnDevice(h, root.id, ctx);
      assert.equal(await runtime.isConversationLockedLocal(h, root.id, ctx), true);
      assert.equal(await runtime.conversationPeerAllowed(h, root.id, 'mac-1', ctx), false);
      assert.equal(await runtime.upgradeConversationPeer(h, root.id, 'mac-1', ctx), false);
      await runtime.grantFreshConversation(h, root.id, 'mac-1', ctx);
      assert.equal(await runtime.conversationPeerAllowed(h, root.id, 'mac-1', ctx), false);

      assert.equal(await runtime.upgradeConversationPeer(h, root.id, 'mac-1', ctx, { force: true }), true);
      assert.equal(await runtime.isConversationLockedLocal(h, root.id, ctx), false);
      assert.equal(await runtime.conversationPeerAllowed(h, root.id, 'mac-1', ctx), true);
    } finally {
      await h.close(ctx);
    }
  } finally {
    cleanup();
  }
});
