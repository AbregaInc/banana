import { BACKGROUND_CONTEXT as ctx } from '@earendil-works/chord/context';
import { createModels } from '@earendil-works/pi-ai/models';
import { fauxAssistantMessage, fauxProvider, fauxToolCall } from '@earendil-works/pi-ai/providers/faux';
import { Harness, createRegistry, type ConversationId } from '@earendil-works/pi-durable';
import { SqliteStorage } from '@earendil-works/pi-durable/storage/sqlite';
import { NativeDatabase } from './database.ts';
import type { NativeToolInvoker, WorkspaceAction } from './types.ts';
import { WorkspaceDoc, updateWorkspace, workspaceExtension, workspaceRequestText } from './workspace.ts';

export async function runWorkspaceConformance() {
  const results: string[] = [];
  const check = (ok: unknown, name: string) => {
    if (!ok) throw new Error(name);
    results.push(name);
  };
  const models = createModels();
  const registry = createRegistry();
  let validations = 0;
  const native: NativeToolInvoker = async ({ arguments: fields, operationId: id }) => {
    validations++;
    return {
      id,
      kind: fields.kind,
      title: fields.title ?? fields.query,
      ...(fields.sourceRequest ? { sourceRequest: fields.sourceRequest } : {}),
    };
  };
  const extension = workspaceExtension(native, () => 'a3a38a30-85ce-4bdb-8740-205576446310', (api, context) => workspaceRequestText(harness, api, context), true);
  registry.install(extension);
  const open = async () => Harness.open(await SqliteStorage.open(new NativeDatabase()), { models, registry }, ctx);
  let harness = await open();
  try {
    check(
      (extension.tools ?? []).every((t) => (JSON.parse(nativeModelValidateSchema(JSON.stringify(t.parameters))) as { ok: boolean }).ok),
      'All 13 workspace tool schemas translate cleanly for Apple models',
    );
    const root = await harness.root(ctx);
    const id = root.id;
    await updateWorkspace(harness, id, { revision: 0, kind: 'meal', title: 'Breakfast' }, 'meal-1', native, ctx);
    const first = await harness.snapshot(WorkspaceDoc, id, ctx);
    check(first?.revision === 1 && (first.action as WorkspaceAction | null)?.id === 'meal-1', 'Pi commits the native draft and its stable review identity');
    await updateWorkspace(harness, id, { revision: 0, kind: 'meal', title: 'Breakfast' }, 'meal-1', native, ctx);
    check(validations === 1 && (await harness.snapshot(WorkspaceDoc, id, ctx))?.revision === 1, 'Acknowledgement retry neither validates nor commits twice');
    let rejected = false;
    try {
      await updateWorkspace(harness, id, { revision: 0, kind: 'event', title: 'Wrong' }, 'old', native, ctx);
    } catch {
      rejected = true;
    }
    check(rejected, 'Stale revision cannot replace an active draft');
    rejected = false;
    try {
      await updateWorkspace(
        harness,
        id,
        { revision: 1, kind: 'event' },
        'invalid',
        async () => {
          throw new Error('Invalid date');
        },
        ctx,
      );
    } catch {
      rejected = true;
    }
    check(rejected && ((await harness.snapshot(WorkspaceDoc, id, ctx))?.action as WorkspaceAction | null)?.id === 'meal-1', 'Native validation failure preserves the previous workspace');
    await harness.close(ctx);
    harness = await open();
    check(((await harness.snapshot(WorkspaceDoc, id, ctx))?.action as WorkspaceAction | null)?.id === 'meal-1', 'Cold SQLite reopen restores the review draft');
    const other = await harness.createConversation({ ownership: { kind: 'ownerless' } }, ctx);
    check(!(await harness.snapshot(WorkspaceDoc, other.id as ConversationId, ctx)), 'Another conversation does not inherit the draft');
    let release: (() => void) | undefined;
    let began: (() => void) | undefined;
    const started = new Promise<void>((resolve) => {
      began = resolve;
    });
    const late = updateWorkspace(
      harness,
      id,
      { revision: 1, kind: 'event', title: 'Late' },
      'late',
      async (r) => {
        began?.();
        await new Promise<void>((resolve) => {
          release = resolve;
        });
        return native(r);
      },
      ctx,
    ).then(
      () => false,
      () => true,
    );
    await started;
    await updateWorkspace(harness, id, { revision: 1, kind: 'dismiss' }, 'dismiss', native, ctx);
    release?.();
    check(await late, 'An inference result cannot resurrect a draft dismissed during validation');
    check((await harness.snapshot(WorkspaceDoc, id, ctx))?.action === null, 'Dismiss is persisted by Pi');
    const faux = fauxProvider();
    models.setProvider(faux.provider);
    const conversation = await harness.conversation(id, ctx);
    await conversation!.configure({ model: { provider: 'faux', modelId: 'faux-1' } }, ctx);
    let calls = 0;
    faux.setResponses([
      () => {
        calls++;
        return fauxAssistantMessage([fauxToolCall('search_app', { query: 'breakfast', revision: 999 })], { stopReason: 'toolUse' });
      },
      () => {
        calls++;
        return fauxAssistantMessage('Extra');
      },
    ]);
    await (await conversation!.submit({ type: 'input', content: 'Find breakfast', requestId: 'workspace-hook' }, ctx)).wait(ctx);
    const final = await harness.snapshot(WorkspaceDoc, id, ctx);
    check(final?.revision === 3 && (final.action as WorkspaceAction | null)?.kind === 'search', 'Generation hook supplies host revision rather than trusting model metadata');
    check(calls === 1, 'Native workspace publication ends the turn without another inference');
    check((final?.action as WorkspaceAction | null)?.sourceRequest === 'Find breakfast', 'A draft retains the exact user request from its own tool invocation');
    await harness.close(ctx);
    harness = await open();
    check(((await harness.snapshot(WorkspaceDoc, id, ctx))?.action as WorkspaceAction | null)?.sourceRequest === 'Find breakfast', 'Draft provenance survives cold reopen');

    // Batched multi-draft update stores ordered actions and preserves action === actions[0]
    await updateWorkspace(harness, id, { revision: 3, kind: 'event', title: 'Sync', batchId: 'b1', batchIndex: 1 }, 'batch-1', native, ctx);
    await updateWorkspace(harness, id, { revision: 3, kind: 'mailDraft', title: 'Email Sam', batchId: 'b1', batchIndex: 0 }, 'batch-0', native, ctx);
    const batched = await harness.snapshot(WorkspaceDoc, id, ctx);
    check(
      batched?.revision === 5 &&
        batched.actions?.length === 2 &&
        (batched.actions[0] as WorkspaceAction).id === 'batch-0' &&
        (batched.actions[1] as WorkspaceAction).id === 'batch-1' &&
        (batched.action as WorkspaceAction | null)?.id === 'batch-0',
      'Batched multi-draft commits deterministically in batchIndex order regardless of arrival order',
    );

    // Per-card dismiss removes only the matching card
    await updateWorkspace(harness, id, { revision: 5, kind: 'dismiss', actionId: 'batch-0' }, 'dismiss-one', native, ctx);
    const afterPartialDismiss = await harness.snapshot(WorkspaceDoc, id, ctx);
    check(
      afterPartialDismiss?.revision === 6 &&
        afterPartialDismiss.actions?.length === 1 &&
        (afterPartialDismiss.actions[0] as WorkspaceAction).id === 'batch-1' &&
        (afterPartialDismiss.action as WorkspaceAction | null)?.id === 'batch-1',
      'Per-card dismiss removes only that action and advances primary action',
    );

    // Late batched call cannot resurrect after dismiss cleared batchId
    let lateBatchRejected = false;
    try {
      await updateWorkspace(harness, id, { revision: 3, kind: 'note', title: 'Stale', batchId: 'b1', batchIndex: 2 }, 'batch-stale', native, ctx);
    } catch {
      lateBatchRejected = true;
    }
    check(lateBatchRejected, 'Stale batch call fails after dismiss clears the batch');

    // Full dismiss clears all queued actions
    await updateWorkspace(harness, id, { revision: 6, kind: 'dismiss' }, 'dismiss-all', native, ctx);
    const cleared = await harness.snapshot(WorkspaceDoc, id, ctx);
    check(cleared?.revision === 7 && cleared.action === null && (cleared.actions?.length ?? 0) === 0, 'Full dismiss clears all queued actions');

    return { passed: true, total: results.length, results };
  } finally {
    await harness.close(ctx);
  }
}
