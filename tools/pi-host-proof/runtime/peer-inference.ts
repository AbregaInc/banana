import type { Context } from '@earendil-works/chord/context';
import { defineDocFamily, ProviderDoc, type ConversationId, type Harness } from '@earendil-works/pi-durable';

type PeerOwner = Pick<Harness, 'commit' | 'snapshot'>;

type PeerGrantState = {
  peer: string | null;
  lockedLocal?: boolean;
};

// Durable Pi session IDs identify the actual conversation for both ordinary generation and
// compaction. A missing grant starts local-only until eligible upgrade or explicit opt-out.
const PeerGrant = defineDocFamily<PeerGrantState, string | null>({
  kind: 'banana.peer-grant',
  version: 1,
  scope: 'session',
  family: true,
  initial: (peer: string | null) => ({ peer, lockedLocal: false }),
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
    // Only creates when absent so a persisted revocation / local lock cannot be undone by retry.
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
  const grant = await owner.snapshot(PeerGrant, sessionId, ctx);
  return grant?.lockedLocal !== true && grant?.peer === peer;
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

export async function isConversationLockedLocal(
  owner: PeerOwner,
  conversationId: ConversationId,
  ctx: Context,
): Promise<boolean> {
  const state = await owner.snapshot(ProviderDoc, conversationId, ctx);
  if (!state) return false;
  const grant = await owner.snapshot(PeerGrant, state.sessionId, ctx);
  return grant?.lockedLocal === true;
}

export async function upgradeConversationPeer(
  owner: PeerOwner,
  conversationId: ConversationId,
  peer: string | null | undefined,
  ctx: Context,
  options?: { force?: boolean },
): Promise<boolean> {
  if (!peer) return false;
  const state = await owner.snapshot(ProviderDoc, conversationId, ctx);
  if (!state) return false;
  const existing = await owner.snapshot(PeerGrant, state.sessionId, ctx);
  if (existing?.peer === peer && existing.lockedLocal !== true) return true;
  if (existing?.lockedLocal === true && options?.force !== true) return false;
  await owner.commit(async (tx) => {
    const doc = await tx.doc(PeerGrant, state.sessionId, peer);
    doc.peer = peer;
    doc.lockedLocal = false;
  }, ctx);
  return true;
}

export async function pinConversationOnDevice(owner: PeerOwner, conversationId: ConversationId, ctx: Context): Promise<void> {
  const state = await owner.snapshot(ProviderDoc, conversationId, ctx);
  if (!state) return;
  await owner.commit(async (tx) => {
    const doc = await tx.doc(PeerGrant, state.sessionId, null);
    doc.peer = null;
    doc.lockedLocal = true;
  }, ctx);
}

export async function keepEvidenceOnDevice(owner: PeerOwner, conversationId: ConversationId, ctx: Context): Promise<void> {
  const state = await owner.snapshot(ProviderDoc, conversationId, ctx);
  if (!state) return;
  const grant = await owner.snapshot(PeerGrant, state.sessionId, ctx);
  if (grant?.peer || grant?.lockedLocal !== true) {
    await owner.commit(async (tx) => {
      const doc = await tx.doc(PeerGrant, state.sessionId, null);
      doc.peer = null;
      doc.lockedLocal = true;
    }, ctx);
  }
}
