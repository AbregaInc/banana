import type { Context } from '@earendil-works/chord/context';
import {
  AssistantEntry,
  defineDoc,
  UserEntry,
  type ConversationId,
  type EntryRecord,
  type Harness,
} from '@earendil-works/pi-durable';
import { grantFreshConversation } from './peer-inference.ts';

export interface SyncedMessage {
  id: string;
  role: 'user' | 'assistant';
  text: string;
  timestamp: number;
}

export interface SyncedConversation {
  syncId: string;
  title: string;
  updatedAt: number;
  deletedAt: number | null;
  messages: SyncedMessage[];
}

export interface SyncMetaState {
  syncId: string;
  updatedAt: number;
  deletedAt: number | null;
  appliedEntryIds: string[];
  [key: string]: any;
}

export const SyncMetaDoc = defineDoc<SyncMetaState>({
  kind: 'banana.sync-meta',
  version: 1,
  scope: 'conversation',
  history: 'latest',
  fork: 'initial',
  initial: () => ({ syncId: '', updatedAt: 0, deletedAt: null, appliedEntryIds: [] }),
  checkpointWhen: () => true,
});

const ZERO_USAGE = {
  input: 0,
  output: 0,
  cacheRead: 0,
  cacheWrite: 0,
  totalTokens: 0,
  cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, total: 0 },
};

const MAX_SYNC_ENTRY_IDS = 500;

function randomId(uuid?: () => string): string {
  if (uuid) return uuid();
  if (typeof globalThis.crypto?.randomUUID === 'function') {
    return globalThis.crypto.randomUUID();
  }
  const bytes = Array.from({ length: 16 }, () => Math.floor(Math.random() * 256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  const hex = bytes.map((b) => b.toString(16).padStart(2, '0')).join('');
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
}

function textFromContent(content: unknown): string {
  if (typeof content === 'string') return content;
  if (!Array.isArray(content)) return '';
  return content
    .filter((part): part is { type: string; text: string } => Boolean(part && part.type === 'text' && typeof part.text === 'string'))
    .map((part) => part.text)
    .join('\n')
    .trim();
}

function extractSyncedMessage(entry: EntryRecord, originDevice: string): SyncedMessage | null {
  const data = entry.data && typeof entry.data === 'object' && !Array.isArray(entry.data)
    ? (entry.data as Record<string, unknown>)
    : undefined;
  const syncEntryId = typeof data?.syncEntryId === 'string' && data.syncEntryId.length > 0
    ? data.syncEntryId
    : `${originDevice}:${entry.id}`;
  const messages = entry.model ?? [];
  if (entry.kind === UserEntry.kind) {
    const msg = messages.find((m) => m.role === 'user');
    if (!msg) return null;
    const text = textFromContent((msg as { content?: unknown }).content);
    if (!text) return null;
    const timestamp = typeof (msg as { timestamp?: unknown }).timestamp === 'number' ? (msg as { timestamp: number }).timestamp : 0;
    return { id: syncEntryId, role: 'user', text, timestamp };
  }
  if (entry.kind === AssistantEntry.kind) {
    const msg = messages.find((m) => m.role === 'assistant');
    if (!msg) return null;
    const stopReason = (msg as { stopReason?: unknown }).stopReason;
    if (stopReason === 'error' || stopReason === 'aborted') return null;
    const text = textFromContent((msg as { content?: unknown }).content);
    if (!text) return null;
    const timestamp = typeof (msg as { timestamp?: unknown }).timestamp === 'number' ? (msg as { timestamp: number }).timestamp : 0;
    return { id: syncEntryId, role: 'assistant', text, timestamp };
  }
  return null;
}

function trimMessages(
  messages: SyncedMessage[],
  maxMessages: number,
  maxBytes: number,
): SyncedMessage[] {
  let kept = messages.length > maxMessages ? messages.slice(messages.length - maxMessages) : [...messages];
  while (kept.length > 1) {
    const encodedSize = JSON.stringify(kept).length;
    if (encodedSize <= maxBytes) break;
    kept = kept.slice(1);
  }
  return kept;
}

export async function isConversationTombstoned(
  harness: Pick<Harness, 'snapshot'>,
  conversationId: ConversationId,
  ctx: Context,
): Promise<boolean> {
  const meta = await harness.snapshot(SyncMetaDoc, conversationId, ctx);
  return typeof meta?.deletedAt === 'number';
}

export async function tombstoneConversation(
  harness: Pick<Harness, 'snapshot' | 'commit'>,
  conversationId: ConversationId,
  nowMs: number,
  ctx: Context,
  uuid?: () => string,
): Promise<string | null> {
  const existing = await harness.snapshot(SyncMetaDoc, conversationId, ctx);
  const syncId = existing?.syncId && existing.syncId.length > 0 ? existing.syncId : randomId(uuid);
  await harness.commit(async (tx) => {
    const meta = await tx.doc(SyncMetaDoc, conversationId);
    meta.syncId = syncId;
    meta.deletedAt = nowMs;
    meta.updatedAt = Math.max(meta.updatedAt, nowMs);
  }, ctx);
  return syncId;
}

export interface ExportSyncOptions {
  maxConversations?: number;
  maxMessagesPerConversation?: number;
  maxBytesPerConversation?: number;
  uuid?: () => string;
}

export async function exportSyncedConversations(
  harness: Harness,
  originDevice: string,
  ctx: Context,
  options: ExportSyncOptions = {},
): Promise<SyncedConversation[]> {
  const maxConversations = options.maxConversations ?? 40;
  const maxMessages = options.maxMessagesPerConversation ?? 60;
  const maxBytes = options.maxBytesPerConversation ?? 150_000;
  const device = originDevice.trim() || 'device';

  const inspection = await harness.inspect(ctx);
  const busyConversations = new Set<ConversationId>([
    ...inspection.tasks.filter((t) => !t.record.background).map((t) => t.record.conversationId),
    ...inspection.submissions.map((s) => s.conversationId),
  ]);

  const exported: SyncedConversation[] = [];
  const catalog = await harness.commit((tx) => tx.scanConversations({ order: 'descending' }, maxConversations * 2), ctx);
  for (const record of catalog.items) {
    if (record.owner) continue;
    if (exported.length >= maxConversations) break;
    if (busyConversations.has(record.id)) continue;

    const conversation = await harness.conversation(record.id, ctx);
    if (!conversation) continue;

    const meta = await harness.snapshot(SyncMetaDoc, record.id, ctx);
    if (typeof meta?.deletedAt === 'number') {
      if (meta.syncId) {
        exported.push({
          syncId: meta.syncId,
          title: 'Deleted conversation',
          updatedAt: meta.updatedAt,
          deletedAt: meta.deletedAt,
          messages: [],
        });
      }
      continue;
    }

    const page = await conversation.entries({ order: 'descending' }, Math.max(maxMessages * 3, 120), undefined, ctx);
    const ordered = [...page.items].reverse();
    const sorted = ordered
      .map((entry) => extractSyncedMessage(entry, device))
      .filter((item): item is SyncedMessage => item !== null)
      .sort((a, b) => (a.timestamp !== b.timestamp ? a.timestamp - b.timestamp : a.id.localeCompare(b.id)));
    const messages = trimMessages(sorted, maxMessages, maxBytes);
    if (messages.length === 0) continue;

    let syncId = meta?.syncId ?? '';
    const lastTimestamp = messages[messages.length - 1]?.timestamp ?? 0;
    const updatedAt = Math.max(meta?.updatedAt ?? 0, lastTimestamp);
    if (!syncId || updatedAt > (meta?.updatedAt ?? 0)) {
      if (!syncId) syncId = randomId(options.uuid);
      await harness.commit(async (tx) => {
        const doc = await tx.doc(SyncMetaDoc, record.id);
        if (!doc.syncId) doc.syncId = syncId;
        else syncId = doc.syncId;
        if (updatedAt > doc.updatedAt) doc.updatedAt = updatedAt;
      }, ctx);
    }

    const firstUser = messages.find((m) => m.role === 'user')?.text ?? 'Conversation';
    exported.push({
      syncId,
      title: firstUser.slice(0, 80),
      updatedAt,
      deletedAt: null,
      messages,
    });
  }
  return exported;
}

function validSyncedMessage(raw: unknown): raw is SyncedMessage {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return false;
  const candidate = raw as Record<string, unknown>;
  return (
    typeof candidate.id === 'string' &&
    candidate.id.length > 0 &&
    candidate.id.length <= 200 &&
    (candidate.role === 'user' || candidate.role === 'assistant') &&
    typeof candidate.text === 'string' &&
    candidate.text.trim().length > 0 &&
    typeof candidate.timestamp === 'number' &&
    Number.isFinite(candidate.timestamp)
  );
}

export interface ImportSyncResult {
  importedCount: number;
  updatedSyncIds: string[];
  tombstonedCount: number;
}

export async function importSyncedConversations(
  harness: Harness,
  incoming: unknown,
  originDevice: string,
  peer: string | null | undefined,
  agentConfig: { model: { provider: string; modelId: string }; thinkingLevel: 'off' | 'minimal' | 'low' | 'medium' | 'high' | 'xhigh'; instructions: string },
  ctx: Context,
): Promise<ImportSyncResult> {
  if (!Array.isArray(incoming) || incoming.length === 0) {
    return { importedCount: 0, updatedSyncIds: [], tombstonedCount: 0 };
  }
  const device = originDevice.trim() || 'device';

  const inspection = await harness.inspect(ctx);
  const busyConversations = new Set<ConversationId>([
    ...inspection.tasks.filter((t) => !t.record.background).map((t) => t.record.conversationId),
    ...inspection.submissions.map((s) => s.conversationId),
  ]);

  const localBySyncId = new Map<string, ConversationId>();
  let cursor: any = undefined;
  do {
    const page = await harness.commit((tx) => tx.scanConversations({ order: 'descending' }, 100, cursor), ctx);
    for (const record of page.items) {
      if (record.owner) continue;
      const meta = await harness.snapshot(SyncMetaDoc, record.id, ctx);
      if (meta?.syncId) localBySyncId.set(meta.syncId, record.id);
    }
    cursor = page.next;
  } while (cursor !== undefined && localBySyncId.size < 400);

  let importedCount = 0;
  let tombstonedCount = 0;
  const updatedSyncIds: string[] = [];

  for (const raw of incoming.slice(0, 60)) {
    if (!raw || typeof raw !== 'object' || Array.isArray(raw)) continue;
    const item = raw as Record<string, unknown>;
    const syncId = typeof item.syncId === 'string' ? item.syncId.trim() : '';
    const updatedAt = typeof item.updatedAt === 'number' && Number.isFinite(item.updatedAt) ? item.updatedAt : 0;
    const deletedAt = typeof item.deletedAt === 'number' && Number.isFinite(item.deletedAt) ? item.deletedAt : null;
    if (!syncId || syncId.length > 128) continue;

    const rawMessages = Array.isArray(item.messages) ? item.messages.slice(-120) : [];
    const validMessages = rawMessages
      .filter(validSyncedMessage)
      .sort((a, b) => (a.timestamp !== b.timestamp ? a.timestamp - b.timestamp : a.id.localeCompare(b.id)));

    const existingId = localBySyncId.get(syncId);
    if (existingId !== undefined && busyConversations.has(existingId)) {
      continue;
    }

    if (deletedAt !== null) {
      if (existingId !== undefined) {
        const localMeta = await harness.snapshot(SyncMetaDoc, existingId, ctx);
        const latestLocal = localMeta?.updatedAt ?? 0;
        if (deletedAt >= latestLocal && localMeta?.deletedAt !== deletedAt) {
          await harness.commit(async (tx) => {
            const doc = await tx.doc(SyncMetaDoc, existingId);
            doc.deletedAt = deletedAt;
            doc.updatedAt = Math.max(doc.updatedAt, updatedAt, deletedAt);
          }, ctx);
          tombstonedCount++;
        }
      } else {
        const created = await harness.createConversation({ ownership: { kind: 'ownerless' }, agent: agentConfig }, ctx);
        await harness.commit(async (tx) => {
          const doc = await tx.doc(SyncMetaDoc, created.id);
          doc.syncId = syncId;
          doc.deletedAt = deletedAt;
          doc.updatedAt = Math.max(updatedAt, deletedAt);
        }, ctx);
        localBySyncId.set(syncId, created.id);
        tombstonedCount++;
      }
      continue;
    }

    if (validMessages.length === 0) continue;

    if (existingId === undefined) {
      const created = await harness.createConversation({ ownership: { kind: 'ownerless' }, agent: agentConfig }, ctx);
      await grantFreshConversation(harness, created.id, peer, ctx);
      const appliedIds: string[] = [];
      await harness.commit(async (tx) => {
        for (const msg of validMessages) {
          await appendSyncedMessage(tx, created.id, msg);
          appliedIds.push(msg.id);
        }
        const doc = await tx.doc(SyncMetaDoc, created.id);
        doc.syncId = syncId;
        doc.updatedAt = Math.max(updatedAt, validMessages[validMessages.length - 1]!.timestamp);
        doc.deletedAt = null;
        doc.appliedEntryIds = appliedIds.slice(-MAX_SYNC_ENTRY_IDS);
      }, ctx);
      localBySyncId.set(syncId, created.id);
      importedCount += validMessages.length;
      updatedSyncIds.push(syncId);
      continue;
    }

    const conversation = await harness.conversation(existingId, ctx);
    if (!conversation) continue;
    const localMeta = await harness.snapshot(SyncMetaDoc, existingId, ctx);
    if (typeof localMeta?.deletedAt === 'number' && localMeta.deletedAt >= updatedAt) {
      continue;
    }

    const seen = new Set<string>(localMeta?.appliedEntryIds ?? []);
    const page = await conversation.entries({ order: 'descending' }, 200, undefined, ctx);
    for (const entry of page.items) {
      const extracted = extractSyncedMessage(entry, device);
      if (extracted) seen.add(extracted.id);
      seen.add(`${device}:${entry.id}`);
    }

    const missing = validMessages.filter((msg) => !seen.has(msg.id));
    if (missing.length === 0) continue;

    await harness.commit(async (tx) => {
      for (const msg of missing) {
        await appendSyncedMessage(tx, existingId, msg);
        seen.add(msg.id);
      }
      const doc = await tx.doc(SyncMetaDoc, existingId);
      doc.syncId = syncId;
      doc.deletedAt = null;
      doc.updatedAt = Math.max(doc.updatedAt, updatedAt, missing[missing.length - 1]!.timestamp);
      const mergedIds = [...(doc.appliedEntryIds ?? [])];
      for (const msg of missing) {
        if (!mergedIds.includes(msg.id)) mergedIds.push(msg.id);
      }
      doc.appliedEntryIds = mergedIds.slice(-MAX_SYNC_ENTRY_IDS);
    }, ctx);
    importedCount += missing.length;
    updatedSyncIds.push(syncId);
  }

  return { importedCount, updatedSyncIds, tombstonedCount };
}

async function appendSyncedMessage(
  tx: Parameters<Parameters<Harness['commit']>[0]>[0],
  conversationId: ConversationId,
  msg: SyncedMessage,
): Promise<void> {
  if (msg.role === 'user') {
    await tx.appendEntry(conversationId, {
      kind: UserEntry.kind,
      model: [{ role: 'user', content: msg.text, timestamp: msg.timestamp }],
      data: { syncEntryId: msg.id },
    });
  } else {
    await tx.appendEntry(conversationId, {
      kind: AssistantEntry.kind,
      model: [
        {
          role: 'assistant',
          content: [{ type: 'text', text: msg.text }],
          api: 'banana-synced',
          provider: 'synced',
          model: 'synced',
          stopReason: 'stop',
          usage: ZERO_USAGE,
          timestamp: msg.timestamp,
        },
      ],
      data: { syncEntryId: msg.id },
    });
  }
}
