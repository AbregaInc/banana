import type { Context } from '@earendil-works/chord/context';
import {
  defineDoc,
  defineExtension,
  defineTool,
  GenerationTask,
  hook,
  section,
  type ConversationId,
  type Harness,
  type JsonObject,
  type ToolExecutionApi,
  type ToolExecutionResult,
} from '@earendil-works/pi-durable';
import { getCurrentSystemMessage } from '@earendil-works/pi-ai/utils/transcript';
import { Type, type TProperties } from 'typebox';
import type { NativeToolInvoker, WorkspaceAction } from './types.ts';
import { brief } from './workspace-brief.ts';
import { foodReadDenied } from './nutrition-presentation.ts';
import { latestUserRequest } from './user-turn.ts';

export { brief };

export type WorkspaceBatchSlot = {
  index: number;
  operation: string;
  action: JsonObject;
};

export type WorkspaceDocState = {
  revision: number;
  action: JsonObject | null;
  actions?: JsonObject[];
  operation: string | null;
  operations?: string[];
  batchId?: string | null;
  batchBaseRevision?: number | null;
  batchSlots?: WorkspaceBatchSlot[];
  lastSavedSummary?: string | null;
  savedActionIds?: string[];
};

const ACTION_KIND_LABELS: Record<string, [string, string]> = {
  event: ['event', 'events'],
  eventUpdate: ['event update', 'event updates'],
  eventCancel: ['event cancellation', 'event cancellations'],
  eventRsvp: ['RSVP', 'RSVPs'],
  task: ['reminder', 'reminders'],
  taskUpdate: ['reminder update', 'reminder updates'],
  note: ['note', 'notes'],
  noteUpdate: ['note update', 'note updates'],
  meal: ['meal', 'meals'],
  mealUpdate: ['meal update', 'meal updates'],
  mailDraft: ['email draft', 'email drafts'],
  mailTriage: ['email action', 'email actions'],
  whatsAppDraft: ['WhatsApp message', 'WhatsApp messages'],
  whatsAppTriage: ['WhatsApp action', 'WhatsApp actions'],
  alarm: ['alarm', 'alarms'],
  routineAction: ['routine update', 'routine updates'],
  takenLog: ['Taken log', 'Taken logs'],
};

export function summarizeSavedActions(actions: ReadonlyArray<WorkspaceAction>): string {
  if (!actions.length) return '';
  const groups = new Map<string, WorkspaceAction[]>();
  for (const action of actions) {
    const key = String(action.kind ?? 'item');
    const bucket = groups.get(key) ?? [];
    bucket.push(action);
    groups.set(key, bucket);
  }
  const parts: string[] = [];
  for (const [kind, items] of groups) {
    const [singular, plural] = ACTION_KIND_LABELS[kind] ?? [kind, `${kind}s`];
    const label = items.length === 1 ? `1 ${singular}` : `${items.length} ${plural}`;
    const titles = [...new Set(items.map((item) => (typeof item.title === 'string' ? item.title.trim() : '')).filter(Boolean))];
    const days = [...new Set(items.map((item) => (typeof item.day === 'string' ? item.day.trim() : '')).filter(Boolean))].sort();
    const details: string[] = [];
    if (titles.length === 1) details.push(`"${titles[0]}"`);
    else if (titles.length > 1) details.push(titles.slice(0, 3).map((t) => `"${t}"`).join(', ') + (titles.length > 3 ? ', …' : ''));
    if (days.length === 1) details.push(days[0]);
    else if (days.length > 1) details.push(`${days[0]} to ${days[days.length - 1]}`);
    parts.push(details.length ? `${label} (${details.join(', ')})` : label);
  }
  return parts.join('; ');
}

export async function pruneSavedWorkspaceActions(
  owner: WorkspaceOwner,
  conversationId: ConversationId,
  savedActionIds: ReadonlyArray<string>,
  ctx: Context,
): Promise<void> {
  const idSet = new Set(savedActionIds.filter((id) => typeof id === 'string' && id.length > 0));
  await owner.commit(async (tx) => {
    const doc = await tx.doc(WorkspaceDoc, conversationId);
    const existing = (Array.isArray(doc.actions) && doc.actions.length > 0 ? doc.actions : doc.action ? [doc.action] : []) as WorkspaceAction[];
    if (!existing.length) return;
    const savedItems: WorkspaceAction[] = [];
    const remaining: JsonObject[] = [];
    for (const item of existing) {
      const id = typeof item.id === 'string' ? item.id : '';
      if (item.saved === true || (id && idSet.has(id))) {
        savedItems.push({ ...item, saved: true });
      } else {
        remaining.push(item as unknown as JsonObject);
      }
    }
    if (!savedItems.length) return;
    doc.revision = doc.revision + 1;
    doc.actions = remaining;
    doc.action = remaining[0] ?? null;
    if (!remaining.length) {
      doc.batchId = null;
      doc.batchBaseRevision = null;
      doc.batchSlots = [];
      doc.operations = [];
    } else if (Array.isArray(doc.batchSlots)) {
      const remainingIds = new Set(remaining.map((item) => (item as { id?: unknown }).id));
      doc.batchSlots = doc.batchSlots.filter((slot) => remainingIds.has((slot.action as { id?: unknown }).id));
    }
    doc.lastSavedSummary = summarizeSavedActions(savedItems);
    const mergedSavedIds = new Set<string>(Array.isArray(doc.savedActionIds) ? doc.savedActionIds : []);
    for (const item of savedItems) {
      if (typeof item.id === 'string' && item.id) mergedSavedIds.add(item.id);
    }
    doc.savedActionIds = [...mergedSavedIds].slice(-200);
  }, ctx);
}

type WorkspaceOwner = Pick<Harness, 'snapshot' | 'commit'>;

export const WorkspaceDoc = defineDoc<WorkspaceDocState>({
  kind: 'banana.workspace',
  version: 1,
  scope: 'conversation',
  history: 'latest',
  fork: 'current',
  initial: () => ({ revision: 0, action: null, actions: [], operation: null, operations: [] }),
  checkpointWhen: () => true,
});

export async function updateWorkspace(
  owner: WorkspaceOwner,
  conversationId: ConversationId,
  fields: Record<string, unknown>,
  operation: string,
  nativeTool: NativeToolInvoker,
  ctx: Context,
  maxBatchActions = 4,
): Promise<WorkspaceAction | null> {
  const before = await owner.snapshot(WorkspaceDoc, conversationId, ctx);
  if (before?.operation === operation) return before.action as WorkspaceAction | null;
  if (Array.isArray(before?.operations)) {
    const existingIdx = before.operations.indexOf(operation);
    if (existingIdx >= 0 && Array.isArray(before.actions) && before.actions[existingIdx]) {
      return before.actions[existingIdx] as WorkspaceAction;
    }
  }
  const revision = before?.revision ?? 0;
  if (fields.kind === 'markSaved') {
    const rawIds = Array.isArray(fields.actionIds) ? fields.actionIds : [];
    const idSet = new Set(rawIds.filter((id): id is string => typeof id === 'string' && id.length > 0));
    if (idSet.size === 0) return (before?.action as WorkspaceAction | null) ?? null;
    let updatedPrimary: WorkspaceAction | null = null;
    await owner.commit(async (tx) => {
      const doc = await tx.doc(WorkspaceDoc, conversationId);
      const existing = (Array.isArray(doc.actions) && doc.actions.length > 0 ? doc.actions : doc.action ? [doc.action] : []) as WorkspaceAction[];
      if (!existing.length) return;
      let changed = false;
      const nextActions = existing.map((item) => {
        if (typeof item.id === 'string' && idSet.has(item.id) && item.saved !== true) {
          changed = true;
          return { ...item, saved: true } as unknown as JsonObject;
        }
        return item as unknown as JsonObject;
      });
      if (!changed) {
        updatedPrimary = (nextActions[0] as WorkspaceAction | undefined) ?? null;
        return;
      }
      doc.revision = doc.revision + 1;
      doc.actions = nextActions;
      doc.action = nextActions[0] ?? null;
      if (Array.isArray(doc.batchSlots)) {
        doc.batchSlots = doc.batchSlots.map((slot) => {
          const slotId = (slot.action as { id?: unknown }).id;
          if (typeof slotId === 'string' && idSet.has(slotId)) {
            return { ...slot, action: { ...slot.action, saved: true } };
          }
          return slot;
        });
      }
      const savedNow = (nextActions as WorkspaceAction[]).filter((item) => item.saved === true);
      if (savedNow.length > 0) {
        doc.lastSavedSummary = summarizeSavedActions(savedNow);
      }
      const mergedSavedIds = new Set<string>(Array.isArray(doc.savedActionIds) ? doc.savedActionIds : []);
      for (const id of idSet) mergedSavedIds.add(id);
      doc.savedActionIds = [...mergedSavedIds].slice(-200);
      updatedPrimary = (nextActions[0] as WorkspaceAction | undefined) ?? null;
    }, ctx);
    return updatedPrimary;
  }
  const batchId = typeof fields.batchId === 'string' && fields.batchId ? fields.batchId : null;
  const batchIndex = typeof fields.batchIndex === 'number' && Number.isInteger(fields.batchIndex) ? fields.batchIndex : 0;
  const inActiveBatch = Boolean(batchId && before?.batchId === batchId && before?.batchBaseRevision === fields.revision);
  if (fields.revision !== revision && !inActiveBatch) throw new Error('The workspace changed. Try again.');

  const {
    batchId: _ignoredBatchId,
    batchIndex: _ignoredBatchIndex,
    deviceEvidenceOnly,
    ...forwardFields
  } = fields as Record<string, unknown> & {
    batchId?: unknown;
    batchIndex?: unknown;
    deviceEvidenceOnly?: unknown;
  };

  let prepared: WorkspaceAction | null;
  if (fields.kind === 'dismiss') {
    prepared = null;
  } else {
    prepared = (await nativeTool(
      {
        name: 'app_workspace',
        arguments: forwardFields,
        operationId: operation,
        ...(deviceEvidenceOnly === true ? { deviceEvidenceOnly: true } : {}),
      },
      ctx.abortSignal,
    )) as WorkspaceAction;
  }

  let committedPrimary: WorkspaceAction | null = prepared;
  await owner.commit(async (tx) => {
    const doc = await tx.doc(WorkspaceDoc, conversationId);
    if (doc.operation === operation || (Array.isArray(doc.operations) && doc.operations.includes(operation))) return;
    if (fields.kind === 'dismiss') {
      if (doc.revision !== revision) throw new Error('The workspace changed while preparing this action. Try again.');
      doc.revision = revision + 1;
      doc.batchId = null;
      doc.batchBaseRevision = null;
      doc.batchSlots = [];
      if (typeof fields.actionId === 'string' && fields.actionId) {
        const existing = Array.isArray(doc.actions) ? doc.actions : doc.action ? [doc.action] : [];
        const remaining = existing.filter((item) => (item as { id?: unknown }).id !== fields.actionId);
        doc.actions = remaining;
        doc.action = remaining[0] ?? null;
        committedPrimary = (remaining[0] as WorkspaceAction | undefined) ?? null;
      } else {
        doc.actions = [];
        doc.action = null;
        committedPrimary = null;
      }
      doc.operation = operation;
      doc.operations = [];
      return;
    }

    const expectedBasis = fields.revision;
    const batchMatches = Boolean(batchId && doc.batchId === batchId && doc.batchBaseRevision === expectedBasis);
    if (doc.revision !== expectedBasis && !batchMatches) {
      throw new Error('The workspace changed while preparing this action. Try again.');
    }

    if (batchId && prepared) {
      const priorSlots = batchMatches && Array.isArray(doc.batchSlots) ? doc.batchSlots : [];
      const nextSlots = [...priorSlots, { index: batchIndex, operation, action: prepared as unknown as JsonObject }].sort(
        (a, b) => a.index - b.index,
      );
      const bounded = nextSlots.slice(0, Math.max(1, maxBatchActions));
      doc.batchId = batchId;
      doc.batchBaseRevision = typeof expectedBasis === 'number' ? expectedBasis : doc.revision;
      doc.batchSlots = bounded;
      doc.actions = bounded.map((s) => s.action);
      doc.action = doc.actions[0] ?? null;
      doc.operations = bounded.map((s) => s.operation);
      doc.operation = operation;
      doc.lastSavedSummary = null;
      doc.revision = doc.revision + 1;
      return;
    }

    doc.revision = doc.revision + 1;
    doc.batchId = null;
    doc.batchBaseRevision = null;
    doc.batchSlots = [];
    doc.action = prepared as unknown as JsonObject | null;
    doc.actions = prepared ? [prepared as unknown as JsonObject] : [];
    doc.operation = operation;
    doc.operations = prepared ? [operation] : [];
    doc.lastSavedSummary = null;
  }, ctx);
  return committedPrimary;
}

export async function workspaceRequestText(
  harness: Pick<Harness, 'conversation'>,
  api: Pick<ToolExecutionApi, 'conversationId' | 'memo'>,
  ctx: Context,
): Promise<string> {
  const remembered = await api.memo<string>('workspace-request-text', ctx);
  if (remembered !== undefined) return remembered;
  const conversation = await harness.conversation(api.conversationId, ctx);
  if (!conversation) return '';
  const text = await latestUserRequest((cursor) => conversation.entries({ order: 'descending' }, 25, cursor, ctx));
  return api.memo('workspace-request-text', text, ctx);
}

const weekdayEnum = Type.String({ enum: ['SU', 'MO', 'TU', 'WE', 'TH', 'FR', 'SA'] });

export function workspaceExtension(
  nativeTool: NativeToolInvoker,
  uuid: () => string,
  requestText: (api: ToolExecutionApi, ctx: Context) => Promise<string | undefined> = async () => undefined,
  mailAvailable = false,
  deferredTools?: ReadonlySet<string>,
  prepareDeviceMail?: (toolName: string, api: ToolExecutionApi, ctx: Context) => Promise<boolean>,
  maxBatchActions = 4,
  whatsAppAvailable = false,
  foodAvailable = true,
) {
  const names = new Set([
    'prepare_meal',
    'prepare_meal_update',
    'prepare_event',
    'prepare_event_from_email',
    'prepare_event_update',
    'prepare_event_cancel',
    'prepare_event_rsvp',
    'prepare_mail_draft',
    'prepare_mail_reply',
    'prepare_mail_triage',
    'prepare_whatsapp_reply',
    'prepare_whatsapp_triage',
    'prepare_task',
    'prepare_task_update',
    'prepare_note_update',
    'prepare_alarm',
    'prepare_routine_action',
    'prepare_taken_log',
    'search_app',
    'search_mail',
    'open_page',
  ]);
  const day = { day: Type.Optional(Type.String({ description: 'The day word as the person said it: today, tomorrow, yesterday, a weekday, or YYYY-MM-DD. Default today.' })) };
  const tool = <T extends TProperties>(
    name: string,
    description: string,
    fields: T,
    kind: string,
    sectionName?: string,
    extraFields?: (args: Record<string, unknown>) => Record<string, unknown>,
  ) =>
    defineTool({
      name,
      description,
      parameters: Type.Object(
        {
          ...fields,
          revision: Type.Optional(Type.Integer()),
          batchId: Type.Optional(Type.String()),
          batchIndex: Type.Optional(Type.Integer()),
        },
        { additionalProperties: false },
      ),
      replay: 'safe',
      ...(deferredTools?.has(name) ? { deferred: true as const } : {}),
      execute: async (args, api, ctx): Promise<ToolExecutionResult> => {
        const operation = await api.memo('workspace-operation', uuid(), ctx);
        const sourceRequest = await requestText(api, ctx);
        const deviceEvidenceOnly = prepareDeviceMail ? await prepareDeviceMail(name, api, ctx) : false;
        const typedArgs = args as Record<string, unknown>;
        if ((name === 'search_app' && !sourceRequest) || foodReadDenied(name, sourceRequest ?? '', typedArgs)) {
          throw new Error('Choose a section to search without accessing food logs.');
        }
        const extra = extraFields ? extraFields(typedArgs) : {};
        const action = await updateWorkspace(
          api,
          api.conversationId,
          {
            ...typedArgs,
            ...extra,
            kind,
            ...(sectionName ? { section: sectionName } : {}),
            ...(sourceRequest ? { sourceRequest } : {}),
            ...(deviceEvidenceOnly ? { deviceEvidenceOnly: true } : {}),
          },
          operation,
          nativeTool,
          ctx,
          maxBatchActions,
        );
        return {
          output: [{ type: 'text', text: JSON.stringify({ action: brief(action), saved: false, instruction: 'The native workspace is the answer. Review and save there.' }) }],
          control: { terminate: true },
        };
      },
    });
  return defineExtension({
    name: 'banana-workspace',
    hooks: [
      hook(GenerationTask, {
        beforeRequest: async ({ messages }, api, ctx) => {
          const text = getCurrentSystemMessage(messages)?.sections?.['app-workspace'] ?? '';
          const match = text.match(/^(?:<app-workspace>\n)?Revision (\d+)\n/);
          if (match) await api.memo('workspace-basis', Number(match[1]), ctx);
        },
        afterResponse: async (message, api, ctx) => {
          const revision = await api.memo<number>('workspace-basis', ctx);
          const workspaceCalls = message.content.filter(
            (part): part is Extract<(typeof message.content)[number], { type: 'toolCall' }> => part.type === 'toolCall' && names.has(part.name),
          );
          if (!workspaceCalls.length) return;
          if (!Number.isSafeInteger(revision)) throw new Error('Missing workspace revision.');
          const batchId = workspaceCalls.length > 1 ? uuid() : undefined;
          workspaceCalls.forEach((part, index) => {
            part.arguments = {
              ...part.arguments,
              revision: revision!,
              ...(batchId ? { batchId, batchIndex: index } : {}),
            };
          });
        },
      }),
    ],
    sections: [
      section('app-workspace', async ({ read, conversationId }, ctx) => {
        const doc = await read.snapshot(WorkspaceDoc, conversationId, ctx);
        const actions = (Array.isArray(doc?.actions) && doc.actions.length > 0 ? doc.actions : doc?.action ? [doc.action] : []) as WorkspaceAction[];
        const pending = actions.filter((item) => item.saved !== true);
        const savedNow = actions.filter((item) => item.saved === true);
        const savedLine =
          savedNow.length > 0
            ? `Already confirmed and saved by the user: ${summarizeSavedActions(savedNow)}.\n`
            : doc?.lastSavedSummary
              ? `Previously confirmed and saved by the user: ${doc.lastSavedSummary}.\n`
              : '';
        const workspaceSummary =
          pending.length > 1
            ? JSON.stringify(pending.map((item) => brief(item)))
            : JSON.stringify(brief(pending[0] ?? null));
        return (
          `Revision ${doc?.revision ?? 0}\n` +
          savedLine +
          `Draft/confirmation tools open native review and never auto-save or auto-send; never claim unsaved drafts are saved/sent. When multiple drafts or confirmations are requested in one turn, emit all of them together (up to ${maxBatchActions}). Workspace: ` +
          workspaceSummary
        );
      }),
    ],
    tools: [
      tool(
        'prepare_meal',
        'Prepare a NEW meal draft for review from user-supplied foods and amounts (never estimate nutrition or copy existing meals).',
        { title: Type.Optional(Type.String()), foods: Type.Array(Type.Object({ name: Type.String(), quantity: Type.String() }, { additionalProperties: false })), ...day },
        'meal',
      ),
      tool(
        'prepare_event',
        'Prepare ONE new event (one-off or recurring, guests, calendar) for review. Copy day words verbatim. For email-proposed times use prepare_event_from_email; for edits use prepare_event_update. Ask if time/AM/PM missing.',
        {
          title: Type.String({ description: 'Title verbatim.' }),
          day: Type.Optional(Type.String({ description: 'today, tomorrow, weekday, or YYYY-MM-DD.' })),
          time: Type.Optional(Type.String({ description: '24h HH:mm; omit if all-day.' })),
          durationMinutes: Type.Optional(Type.Integer({ description: 'Default 60.' })),
          isAllDay: Type.Optional(Type.Boolean()),
          location: Type.Optional(Type.String()),
          notes: Type.Optional(Type.String()),
          calendar: Type.Optional(Type.String({ description: 'Target calendar name.' })),
          guests: Type.Optional(Type.Array(Type.String(), { description: 'Guest emails (resolve via search_contacts first).' })),
          recurrence: Type.Optional(Type.String({ enum: ['daily', 'weekdays', 'weekly', 'monthly', 'yearly'] })),
          recurrenceInterval: Type.Optional(Type.Integer()),
          recurrenceWeekdays: Type.Optional(Type.Array(weekdayEnum)),
          recurrenceUntil: Type.Optional(Type.String({ description: 'YYYY-MM-DD or day word.' })),
          recurrenceCount: Type.Optional(Type.Integer()),
        },
        'event',
      ),
      ...(mailAvailable
        ? [
            tool(
              'prepare_event_from_email',
              'Draft ONE new event from an email time proposal (preferred over prepare_event after read_mail_thread / check_calendar_interval). Never saves.',
              {
                title: Type.String(),
                sourceStart: Type.String({ description: 'ISO-8601 start with offset.' }),
                sourceEnd: Type.String({ description: 'ISO-8601 end with offset.' }),
                notes: Type.String({ description: 'Email subject/sender attribution.' }),
                calendar: Type.Optional(Type.String()),
                guests: Type.Optional(Type.Array(Type.String())),
              },
              'event',
            ),
          ]
        : []),
      tool(
        'prepare_event_update',
        'Confirmation card to edit, reschedule, move calendar, change recurrence, or update guests on an existing event (never auto-saves). Call list_calendar_events first to get eventKey (or pass eventTitle and eventDay).',
        {
          eventKey: Type.Optional(Type.String({ description: 'Exact eventKey from list_calendar_events in this turn.' })),
          eventTitle: Type.Optional(Type.String()),
          eventDay: Type.Optional(Type.String()),
          newTitle: Type.Optional(Type.String()),
          newDay: Type.Optional(Type.String()),
          newTime: Type.Optional(Type.String({ description: '24h HH:mm.' })),
          newDurationMinutes: Type.Optional(Type.Integer()),
          newIsAllDay: Type.Optional(Type.Boolean()),
          newLocation: Type.Optional(Type.String()),
          newNotes: Type.Optional(Type.String()),
          newCalendar: Type.Optional(Type.String()),
          addGuests: Type.Optional(Type.Array(Type.String())),
          removeGuests: Type.Optional(Type.Array(Type.String())),
          recurrence: Type.Optional(Type.String({ enum: ['none', 'daily', 'weekdays', 'weekly', 'monthly', 'yearly'] })),
          recurrenceInterval: Type.Optional(Type.Integer()),
          recurrenceWeekdays: Type.Optional(Type.Array(weekdayEnum)),
          recurrenceUntil: Type.Optional(Type.String()),
          recurrenceCount: Type.Optional(Type.Integer()),
          scope: Type.Optional(Type.String({ enum: ['occurrence', 'this_and_following', 'series'] })),
        },
        'eventUpdate',
      ),
      tool(
        'prepare_event_cancel',
        'Confirmation card to cancel/delete an existing event (never silent). Call list_calendar_events first to get eventKey (or pass eventTitle and eventDay).',
        {
          eventKey: Type.Optional(Type.String({ description: 'Exact eventKey from list_calendar_events in this turn.' })),
          eventTitle: Type.Optional(Type.String()),
          eventDay: Type.Optional(Type.String()),
          scope: Type.Optional(Type.String({ enum: ['occurrence', 'this_and_following', 'series'] })),
        },
        'eventCancel',
      ),
      tool(
        'prepare_event_rsvp',
        'Confirmation card to RSVP (accepted, declined, tentative) to an invite. Call list_calendar_events first to get eventKey (or pass eventTitle and eventDay).',
        {
          eventKey: Type.Optional(Type.String({ description: 'Exact eventKey from list_calendar_events in this turn.' })),
          eventTitle: Type.Optional(Type.String()),
          eventDay: Type.Optional(Type.String()),
          response: Type.String({ enum: ['accepted', 'declined', 'tentative'] }),
        },
        'eventRsvp',
      ),
      tool(
        'prepare_task',
        'Open ONE new reminder/task draft for review. Use prepare_task_update to complete, reschedule, edit, or delete an existing reminder.',
        {
          title: Type.String(),
          day: Type.Optional(Type.String({ description: 'today, tomorrow, weekday, or YYYY-MM-DD.' })),
          time: Type.Optional(Type.String({ description: '24h HH:mm.' })),
          priority: Type.Optional(Type.Integer({ description: '1 high, 5 medium, 9 low.' })),
          notes: Type.Optional(Type.String()),
        },
        'task',
      ),
      tool(
        'prepare_task_update',
        'Confirmation card to complete, reopen, reschedule, edit, or delete an existing reminder/task (never silent). Call list_tasks first when the title is ambiguous.',
        {
          action: Type.String({ enum: ['complete', 'reopen', 'update', 'delete'] }),
          taskId: Type.Optional(Type.String({ description: 'Task ID from list_tasks if known.' })),
          taskTitle: Type.Optional(Type.String({ description: 'Reminder title to match.' })),
          newTitle: Type.Optional(Type.String()),
          newDay: Type.Optional(Type.String({ description: 'today, tomorrow, weekday, or YYYY-MM-DD.' })),
          newTime: Type.Optional(Type.String({ description: '24h HH:mm.' })),
          newPriority: Type.Optional(Type.Integer({ description: '0 none, 1 high, 5 medium, 9 low.' })),
          newNotes: Type.Optional(Type.String()),
        },
        'taskUpdate',
      ),
      tool(
        'prepare_note_update',
        'Confirmation card to append text to, replace text in, archive, or unarchive an existing note (never silent).',
        {
          action: Type.String({ enum: ['append', 'replace', 'archive', 'unarchive'] }),
          noteId: Type.Optional(Type.String({ description: 'Note UUID from list_notes.' })),
          noteTitle: Type.Optional(Type.String({ description: 'Title or keyword to match a note.' })),
          text: Type.Optional(Type.String({ description: 'Text to append or replace (required for append/replace).' })),
        },
        'noteUpdate',
      ),
      tool(
        'prepare_alarm',
        'Confirmation card to set a one-off alarm or cancel an existing alarm (never silent).',
        {
          action: Type.String({ enum: ['create', 'cancel'] }),
          label: Type.Optional(Type.String({ description: 'Alarm label (e.g. "Leave for airport").' })),
          day: Type.Optional(Type.String({ description: 'today, tomorrow, weekday, or YYYY-MM-DD.' })),
          time: Type.Optional(Type.String({ description: '24h HH:mm.' })),
          inMinutes: Type.Optional(Type.Integer({ description: 'Minutes from now (1..1440), e.g. 20 for "in 20 minutes".' })),
          alarmId: Type.Optional(Type.String({ description: 'Existing alarm ID from read_alarms when cancelling.' })),
        },
        'alarm',
      ),
      tool(
        'prepare_routine_action',
        'Confirmation card to mark a routine done today, skip it today, or enable/disable it (never silent).',
        {
          action: Type.String({ enum: ['complete_today', 'skip_today', 'enable', 'disable'] }),
          routineId: Type.Optional(Type.String()),
          name: Type.Optional(Type.String({ description: 'Routine name to match.' })),
        },
        'routineAction',
      ),
      ...(foodAvailable
        ? [
            tool(
              'prepare_taken_log',
              'Confirmation card to log one or more supplements or medications as taken or skipped in Taken (never silent). For casual phrases like "my pills", "my meds", "my vitamins", or "morning/evening doses", call read_taken first to match exact scheduled items rather than blindly setting allDue: true.',
              {
                status: Type.Optional(Type.String({ enum: ['taken', 'skipped'], description: 'Default taken.' })),
                names: Type.Optional(Type.Array(Type.String(), { description: 'Supplement/medication names to log.' })),
                ids: Type.Optional(Type.Array(Type.String(), { description: 'IDs from read_taken.' })),
                allDue: Type.Optional(Type.Boolean({ description: 'Set true to log all currently due items for that day.' })),
                ...day,
              },
              'takenLog',
            ),
            tool(
              'prepare_meal_update',
              'Confirmation card to edit or delete an already logged meal (never silent).',
              {
                action: Type.String({ enum: ['update', 'delete'] }),
                mealId: Type.Optional(Type.String()),
                mealTitle: Type.Optional(Type.String({ description: 'Meal name or food keyword to match.' })),
                newTitle: Type.Optional(Type.String()),
                foods: Type.Optional(Type.Array(Type.Object({ name: Type.String(), quantity: Type.String() }, { additionalProperties: false }))),
                ...day,
              },
              'mealUpdate',
            ),
          ]
        : []),
      ...(whatsAppAvailable
        ? [
            tool(
              'prepare_whatsapp_reply',
              'Prepare a WhatsApp message or reply confirmation card (NEVER auto-sends). Resolve the recipient chat with read_whatsapp_chats or search_contacts if unsure.',
              {
                chatJID: Type.Optional(Type.String({ description: 'Exact chatJID from read_whatsapp_chats or search_contacts.' })),
                chat: Type.Optional(Type.String({ description: 'Contact name, group name, or phone number.' })),
                body: Type.String({ description: 'The message text to review before sending.' }),
              },
              'whatsAppDraft',
            ),
            tool(
              'prepare_whatsapp_triage',
              'Confirmation card to archive, unarchive, mark_read, or mark_unread WhatsApp chats (never silent).',
              {
                action: Type.String({ enum: ['archive', 'unarchive', 'mark_read', 'mark_unread'] }),
                chatJIDs: Type.Optional(Type.Array(Type.String())),
                chat: Type.Optional(Type.String({ description: 'Chat or contact name to match.' })),
              },
              'whatsAppTriage',
            ),
          ]
        : []),
      tool(
        'search_app',
        'Open UI search card for one named event or quoted phrase (terminates turn; never use to read notes/voice notes—use list_notes/read_note).',
        { query: Type.String(), section: Type.Optional(Type.String({ enum: ['plan', 'notes'] })) },
        'search',
      ),
      ...(mailAvailable
        ? [
            tool(
              'search_mail',
              'Metadata search card ONLY (subject/sender/date/selectionKey—never bodies). Pass includeRemote: true if local cache misses. Never call just to read an email (use read_mail_thread) or for Spam/Trash.',
              {
                query: Type.Optional(Type.String()),
                sender: Type.Optional(Type.String()),
                unread: Type.Optional(Type.Boolean()),
                period: Type.Optional(Type.String({ enum: ['today', 'yesterday', 'thisWeek', 'lastWeek', 'thisMonth', 'lastMonth', '7days', '30days'] })),
                mailbox: Type.Optional(Type.String({ enum: ['inbox', 'sent', 'drafts', 'starred', 'important', 'all'] })),
                hasAttachment: Type.Optional(Type.Boolean()),
                label: Type.Optional(Type.String()),
                includeRemote: Type.Optional(Type.Boolean()),
                limit: Type.Optional(Type.Integer({ description: '1..25 (default 10).' })),
                cursor: Type.Optional(Type.String({ description: 'Pagination cursor from previous nextCursor.' })),
              },
              'search',
              'mail',
            ),
            tool(
              'prepare_mail_draft',
              'Prepare a NEW email draft review card (NEVER auto-sends). Resolve unknown recipient emails with search_contacts first.',
              {
                to: Type.Array(Type.String(), { description: 'Recipient email addresses.' }),
                cc: Type.Optional(Type.Array(Type.String())),
                bcc: Type.Optional(Type.Array(Type.String())),
                subject: Type.String(),
                body: Type.String(),
                account: Type.Optional(Type.String()),
              },
              'mailDraft',
              undefined,
              () => ({ mode: 'new' }),
            ),
            tool(
              'prepare_mail_reply',
              'Prepare a reply, reply_all, or forward draft card for a thread (NEVER auto-sends).',
              {
                selectionKey: Type.Optional(Type.String()),
                query: Type.Optional(Type.String()),
                sender: Type.Optional(Type.String()),
                mode: Type.Optional(Type.String({ enum: ['reply', 'reply_all', 'forward'] })),
                to: Type.Optional(Type.Array(Type.String())),
                cc: Type.Optional(Type.Array(Type.String())),
                body: Type.String(),
              },
              'mailDraft',
              undefined,
              (args) => ({ mode: typeof args.mode === 'string' && args.mode ? args.mode : 'reply' }),
            ),
            tool(
              'prepare_mail_triage',
              'Confirmation card for mail triage (archive, unarchive, mark_read, mark_unread, star, unstar, snooze, unsnooze, add_label, remove_label, trash, unsubscribe). Never silent.',
              {
                action: Type.String({
                  enum: ['archive', 'unarchive', 'mark_read', 'mark_unread', 'star', 'unstar', 'snooze', 'unsnooze', 'add_label', 'remove_label', 'trash', 'unsubscribe'],
                }),
                selectionKeys: Type.Optional(Type.Array(Type.String())),
                query: Type.Optional(Type.String()),
                sender: Type.Optional(Type.String()),
                mailbox: Type.Optional(Type.String({ enum: ['inbox', 'sent', 'drafts', 'starred', 'important', 'all'] })),
                label: Type.Optional(Type.String()),
                snoozeUntilDay: Type.Optional(Type.String({ description: 'today, tomorrow, weekday, or YYYY-MM-DD.' })),
                snoozeUntilTime: Type.Optional(Type.String({ description: '24h HH:mm (default 09:00).' })),
              },
              'mailTriage',
            ),
          ]
        : []),
      tool(
        'open_page',
        'Open a Banana page, only when the person asks to open, show or go to it.',
        { section: Type.String({ enum: ['plan', 'workouts', 'nutrition', 'notes', 'routines', 'library', 'review', 'assistant', 'settings', ...(mailAvailable ? ['mail'] : [])] }) },
        'navigation',
      ),
    ],
  });
}
