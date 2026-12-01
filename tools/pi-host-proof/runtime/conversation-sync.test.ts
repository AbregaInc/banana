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

test('conversation sync exports text-only turns, round-trips idempotently, merges concurrent turns, and respects tombstones', async () => {
  const { runtime, cleanup } = await loadSyncRuntime();
  try {
    const ctx = runtime.BACKGROUND_CONTEXT;
    const phone = await runtime.Harness.open(new runtime.MemoryStorage(), { models: runtime.createModels(), registry: runtime.createRegistry() }, ctx);
    const mac = await runtime.Harness.open(new runtime.MemoryStorage(), { models: runtime.createModels(), registry: runtime.createRegistry() }, ctx);
    try {
      // Empty root conversation on phone is not exported.
      const phoneRoot = await phone.root(ctx, { agent: agentConfig });
      assert.deepEqual(await runtime.exportSyncedConversations(phone, 'phone-1', ctx), []);

      // Add a conversation on phone with private thinking + tool calls (must be stripped).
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

      // Import onto Mac with peer set; idempotent second import adds 0.
      const macImport1 = await runtime.importSyncedConversations(mac, exportedFromPhone, 'mac-1', 'mac-peer', agentConfig, ctx);
      assert.equal(macImport1.importedCount, 2);
      const macImport2 = await runtime.importSyncedConversations(mac, exportedFromPhone, 'mac-1', 'mac-peer', agentConfig, ctx);
      assert.equal(macImport2.importedCount, 0);

      // Concurrent new turn added on both Mac and Phone without syncing yet.
      const exportedOnMac = await runtime.exportSyncedConversations(mac, 'mac-1', ctx);
      assert.equal(exportedOnMac.length, 1);
      // Exporting Mac back to Phone duplicates nothing.
      const phoneRoundTrip = await runtime.importSyncedConversations(phone, exportedOnMac, 'phone-1', null, agentConfig, ctx);
      assert.equal(phoneRoundTrip.importedCount, 0);

      // Add message on Mac and another on Phone.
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

      // Tombstone on Mac prevents resurrection from older phone snapshot.
      const stalePhoneSnapshot = await runtime.exportSyncedConversations(phone, 'phone-1', ctx);
      await runtime.tombstoneConversation(mac, macConvId, 1000, ctx);
      const macTombstoneExport = await runtime.exportSyncedConversations(mac, 'mac-1', ctx);
      assert.equal(macTombstoneExport[0]!.deletedAt, 1000);
      assert.equal(await runtime.isConversationTombstoned(mac, macConvId, ctx), true);
      const tryResurrect = await runtime.importSyncedConversations(mac, stalePhoneSnapshot, 'mac-1', 'mac-peer', agentConfig, ctx);
      assert.equal(tryResurrect.importedCount, 0);
      assert.equal(await runtime.isConversationTombstoned(mac, macConvId, ctx), true);

      // Syncing tombstone to phone tombstones phone conversation cleanly.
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

      // Busy deferral check: submit a queued/pending input on h2 so h2's conversation is busy.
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

      // Legacy / offline conversation auto-upgrades cleanly.
      assert.equal(await runtime.upgradeConversationPeer(h, root.id, 'mac-1', ctx), true);
      assert.equal(await runtime.conversationPeerAllowed(h, root.id, 'mac-1', ctx), true);

      // Explicit pin on device prevents automatic upgrade.
      await runtime.pinConversationOnDevice(h, root.id, ctx);
      assert.equal(await runtime.isConversationLockedLocal(h, root.id, ctx), true);
      assert.equal(await runtime.conversationPeerAllowed(h, root.id, 'mac-1', ctx), false);
      assert.equal(await runtime.upgradeConversationPeer(h, root.id, 'mac-1', ctx), false);
      await runtime.grantFreshConversation(h, root.id, 'mac-1', ctx);
      assert.equal(await runtime.conversationPeerAllowed(h, root.id, 'mac-1', ctx), false);

      // User force upgrade clears local pin.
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
