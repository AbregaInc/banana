import type { Context } from '@earendil-works/chord/context';
import { defineDocFamily, ProviderDoc, type ConversationId, type Harness } from '@earendil-works/pi-durable';

type PeerOwner = Pick<Harness, 'commit' | 'snapshot'>;

// Durable Pi session IDs identify the actual conversation for both ordinary generation and
// compaction. A missing grant is local-only, including histories created before this policy.
const PeerGrant = defineDocFamily({
  kind: 'banana.peer-grant',
  version: 1,
  scope: 'session',
  family: true,
  initial: (peer: string | null) => ({ peer }),
  checkpointWhen: () => true,
});

export async function grantFreshConversation(
  owner: PeerOwner,
  conversationId: ConversationId,
  peer: string | null | undefined,
  ctx: Context,
): Promise<void> {
  if (!peer) return;
  await owner.commit(async (tx) => {
    const providerState = await tx.doc(ProviderDoc, conversationId);
    if (!providerState) return;
    // Only the new-conversation entry points call this. A retry cannot restore a revoked grant.
    await tx.doc(PeerGrant, providerState.sessionId, peer);
  }, ctx);
}

export async function peerAllowed(
  owner: PeerOwner | undefined,
  sessionId: string | undefined,
  peer: string | null | undefined,
  ctx: Context,
): Promise<boolean> {
  if (!owner || !sessionId || !peer) return false;
  return (await owner.snapshot(PeerGrant, sessionId, ctx))?.peer === peer;
}

export async function conversationPeerAllowed(
  owner: PeerOwner,
  conversationId: ConversationId,
  peer: string | null | undefined,
  ctx: Context,
): Promise<boolean> {
  if (!peer) return false;
  const state = await owner.snapshot(ProviderDoc, conversationId, ctx);
  return peerAllowed(owner, state?.sessionId, peer, ctx);
}

export async function keepEvidenceOnDevice(owner: PeerOwner, conversationId: ConversationId, ctx: Context): Promise<void> {
  const state = await owner.snapshot(ProviderDoc, conversationId, ctx);
  if (!state) return;
  const grant = await owner.snapshot(PeerGrant, state.sessionId, ctx);
  if (grant?.peer) {
    await owner.commit(async (tx) => {
      const doc = await tx.doc(PeerGrant, state.sessionId, null);
      doc.peer = null;
    }, ctx);
  }
}
