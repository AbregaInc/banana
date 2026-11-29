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

export { brief };

export type WorkspaceDocState = {
  revision: number;
  action: JsonObject | null;
  operation: string | null;
};

type WorkspaceOwner = Pick<Harness, 'snapshot' | 'commit'>;

export const WorkspaceDoc = defineDoc<WorkspaceDocState>({
  kind: 'banana.workspace',
  version: 1,
  scope: 'conversation',
  history: 'latest',
  fork: 'current',
  initial: () => ({ revision: 0, action: null, operation: null }),
  checkpointWhen: () => true,
});

export async function updateWorkspace(
  owner: WorkspaceOwner,
  conversationId: ConversationId,
  fields: Record<string, unknown>,
  operation: string,
  nativeTool: NativeToolInvoker,
  ctx: Context,
): Promise<WorkspaceAction | null> {
  const before = await owner.snapshot(WorkspaceDoc, conversationId, ctx);
  if (before?.operation === operation) return before.action as WorkspaceAction | null;
  const revision = before?.revision ?? 0;
  if (fields.revision !== revision) throw new Error('The workspace changed. Try again.');
  const action: WorkspaceAction | null =
    fields.kind === 'dismiss'
      ? null
      : ((await nativeTool({ name: 'app_workspace', arguments: fields, operationId: operation }, ctx.abortSignal)) as WorkspaceAction);
  await owner.commit(async (tx) => {
    const doc = await tx.doc(WorkspaceDoc, conversationId);
    if (doc.operation === operation) return;
    if (doc.revision !== revision) throw new Error('The workspace changed while preparing this action. Try again.');
    doc.revision = revision + 1;
    doc.action = action as unknown as JsonObject | null;
    doc.operation = operation;
  }, ctx);
  return action;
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
  const view = await conversation.context(ctx);
  const user = [...view.messages].reverse().find((message) => message.role === 'user');
  const text =
    typeof user?.content === 'string'
      ? user.content
      : (user?.content ?? [])
          .filter((part): part is { type: 'text'; text: string } => part.type === 'text')
          .map((part) => part.text)
          .join('\n');
  return api.memo('workspace-request-text', text, ctx);
}

export function workspaceExtension(
  nativeTool: NativeToolInvoker,
  uuid: () => string,
  requestText: (api: ToolExecutionApi, ctx: Context) => Promise<string | undefined> = async () => undefined,
  mailAvailable = false,
) {
  const names = new Set(['prepare_meal', 'prepare_event', 'prepare_event_from_email', 'search_app', 'search_mail', 'open_page']);
  const day = { day: Type.Optional(Type.String({ description: 'The day word as the person said it: today, tomorrow, yesterday, a weekday, or YYYY-MM-DD. Default today.' })) };
  const tool = <T extends TProperties>(name: string, description: string, fields: T, kind: string, sectionName?: string) =>
    defineTool({
      name,
      description,
      parameters: Type.Object({ ...fields, revision: Type.Optional(Type.Integer({ description: 'Host metadata; omit.' })) }, { additionalProperties: false }),
      replay: 'safe',
      execute: async (args, api, ctx): Promise<ToolExecutionResult> => {
        const operation = await api.memo('workspace-operation', uuid(), ctx);
        const sourceRequest = await requestText(api, ctx);
        const action = await updateWorkspace(
          api,
          api.conversationId,
          { ...args, kind, ...(sectionName ? { section: sectionName } : {}), ...(sourceRequest ? { sourceRequest } : {}) },
          operation,
          nativeTool,
          ctx,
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
          for (const part of message.content) {
            if (part.type === 'toolCall' && names.has(part.name)) {
              if (!Number.isSafeInteger(revision)) throw new Error('Missing workspace revision.');
              part.arguments = { ...part.arguments, revision: revision! };
            }
          }
        },
      }),
    ],
    sections: [
      section('app-workspace', async ({ read, conversationId }, ctx) => {
        const doc = await read.snapshot(WorkspaceDoc, conversationId, ctx);
        return (
          `Revision ${doc?.revision ?? 0}\n` +
          'Draft tools open native review and never save; never claim a draft is saved. prepare_meal is for a NEW food entry from foods the person listed; prepare_meal_copy repeats an existing logged meal. prepare_event: copy the exact day word into day whenever a day was named (today, tomorrow, weekday, YYYY-MM-DD) including all-day events; omit day only when no day was mentioned. Example: {"title":"Writing retreat","day":"tomorrow","isAllDay":true}. Use nutrition_view with foodName for logged meals or a food, even when the person says find or search. search_app finds a named event or quoted text, not a meal. Recent notes: list_notes. One day\'s schedule: day_plan. Multi-day calendar events: list_calendar_events. Current workspace: ' +
          JSON.stringify(brief((doc?.action ?? null) as WorkspaceAction | null))
        );
      }),
    ],
    tools: [
      tool(
        'prepare_meal',
        'Prepare a NEW meal for native review from foods and amounts the user supplied. Do not estimate nutrition or call this to copy an existing meal.',
        { title: Type.Optional(Type.String()), foods: Type.Array(Type.Object({ name: Type.String(), quantity: Type.String() }, { additionalProperties: false })), ...day },
        'meal',
      ),
      tool(
        'prepare_event',
        'Open a draft of ONE new one-off calendar event for the person to review; it never saves. Call it when the person gives an activity and a clock time (or says all day). When drafting an event from an email time range returned by read_mail_thread (or checked with check_calendar_interval), use prepare_event_from_email instead so exact UTC offsets are preserved. If no clock time was given, or a bare hour like 7 or 12 without AM/PM, call no tool and ask what time. Not for changing, cancelling or repeating events, inviting people or setting alerts.',
        {
          title: Type.String({ description: 'The activity as the person said it, or the quoted title exactly; no command words.' }),
          day: Type.Optional(
            Type.String({
              description:
                'The day word the person said, copied exactly: today, tomorrow, a weekday, or YYYY-MM-DD. Always include it when the person named a day: "X tomorrow at 10:30" is day: "tomorrow", time: "10:30"; "an all-day X tomorrow" is day: "tomorrow", isAllDay: true. Omit only for a time with no day (native code then picks the next occurrence).',
            }),
          ),
          time: Type.Optional(Type.String({ description: 'Start as 24-hour HH:mm; omit only for all-day.' })),
          durationMinutes: Type.Optional(Type.Integer({ description: 'Only a length the person gave. Default 60.' })),
          isAllDay: Type.Optional(Type.Boolean()),
          location: Type.Optional(Type.String()),
          notes: Type.Optional(Type.String()),
        },
        'event',
      ),
      ...(mailAvailable
        ? [
            tool(
              'prepare_event_from_email',
              'Required whenever drafting a calendar event from an email time range (including after check_calendar_interval confirms availability). sourceStart and sourceEnd: copied exactly from read_mail_thread or check_calendar_interval with UTC offsets; notes: what the email says about it. Never saves.',
              { title: Type.String(), sourceStart: Type.String(), sourceEnd: Type.String(), notes: Type.String() },
              'event',
            ),
          ]
        : []),
      tool(
        'search_app',
        'Find records by name or quoted text across Banana; set section to plan for a named calendar event. query: only the words inside the quotes; never include quote marks. For an event, appointment or calendar entry always set section to plan. Only when the person asks to find or look something up, never as a first step toward editing, moving or setting an alert.',
        { query: Type.String(), section: Type.Optional(Type.String({ enum: ['plan', 'notes'], description: 'plan for a named calendar event, notes for text in notes; omit otherwise.' })) },
        'search',
      ),
      ...(mailAvailable
        ? [
            tool(
              'search_mail',
              'Only for showing a visual results card to find or list cached emails by keywords, sender, unread state, mailbox, hasAttachment, label, or period. Never use search_mail to summarize or read an email (use read_mail_thread), and never call it for Spam or Trash (refuse directly with "I can’t").',
              {
                query: Type.Optional(Type.String()),
                sender: Type.Optional(Type.String()),
                unread: Type.Optional(Type.Boolean()),
                period: Type.Optional(Type.String({ enum: ['today', 'yesterday', 'thisWeek', 'lastWeek', 'thisMonth', 'lastMonth', '7days', '30days'] })),
                mailbox: Type.Optional(Type.String({ enum: ['inbox', 'sent', 'drafts', 'starred', 'important', 'all'] })),
                hasAttachment: Type.Optional(Type.Boolean()),
                label: Type.Optional(Type.String()),
                limit: Type.Optional(Type.Integer({ description: 'Threads per page, 1 to 25 (default 10).' })),
                cursor: Type.Optional(Type.String({ description: 'Pagination cursor from a previous nextCursor value. Omit on the first call.' })),
              },
              'search',
              'mail',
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
