import type { Context } from '@earendil-works/chord/context';
import { AssistantEntry, type Conversation, type EntryId, type EntryRecord, type Harness } from '@earendil-works/pi-durable';
import { NutritionDoc } from './nutrition.ts';
import { inheritConversationPeer } from './peer-inference.ts';
import { WorkspaceDoc } from './workspace.ts';

export function canBranchReply(entry: EntryRecord): boolean {
  if (entry.kind !== AssistantEntry.kind || entry.model?.length !== 1) return false;
  const reply = entry.model[0];
  return reply.role === 'assistant' && (reply.stopReason === 'stop' || reply.stopReason === 'length') &&
    reply.content.some((part) => part.type === 'text' && part.text.trim()) &&
    !reply.content.some((part) => part.type === 'toolCall');
}

export async function branchReply(harness: Harness, parent: Conversation, messageId: string, ctx: Context): Promise<Conversation> {
  const id = /^([1-9]\d*):0$/.exec(messageId)?.[1];
  const point = Number(id) as EntryId;
  const entry = Number.isSafeInteger(point) ? await harness.commit((tx) => tx.entry(point), ctx) : undefined;
  if (!entry || !canBranchReply(entry)) throw new Error('This answer can’t be used to start a new chat.');
  const inheritPeer = await inheritConversationPeer(harness, parent.id, ctx);
  return parent.fork(point, {
    ownership: { kind: 'ownerless' },
    init: async (tx, conversation) => {
      await inheritPeer(tx, conversation);
      await tx.retireDoc(WorkspaceDoc, conversation);
      await tx.retireDoc(NutritionDoc, conversation);
    },
  }, ctx);
}
