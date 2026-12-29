import type { NativeMessage, NativeToolCallPart, NativeToolResultMessage } from './types.ts';
import { mayReturnMealRecords } from './nutrition-presentation.ts';

export type ToolResultSummarizer = (
  toolName: string,
  rawText: string,
  refId: number,
  isError: boolean,
) => string;

export interface ContextPruneState {
  readonly messages: NativeMessage[];
  readonly lastUserIndex: number;
  readonly budgetChars: number;
  readonly pressureChars: number;
  readonly targetChars: number;
  currentChars: number;
  archivedCount: number;
  purgedErrorsCount: number;
  dedupedCount: number;
  readonly summarizers?: Readonly<Record<string, ToolResultSummarizer>>;
}

export type ContextPrunePass = (state: ContextPruneState) => void;

export interface CompactionOptions {
  instructions?: string;
  pressureRatio?: number;
  targetRatio?: number;
  passes?: ReadonlyArray<ContextPrunePass>;
  summarizers?: Readonly<Record<string, ToolResultSummarizer>>;
}

export interface CompactionResult {
  messages: NativeMessage[];
  archivedCount: number;
  purgedErrorsCount: number;
  dedupedCount: number;
  estimatedCharsBefore: number;
  estimatedCharsAfter: number;
}

const ARCHIVED_PREFIX = '[Archived ';
const OMITTED_MAIL_TEXT = 'Cached email excerpts omitted from later turns.';

function messageCharLength(message: NativeMessage): number {
  if (message.role === 'user') return message.text.length + 16;
  if (message.role === 'toolResult') return message.toolName.length + message.text.length + 24;
  let total = 24;
  for (const part of message.content ?? []) {
    if (part.type === 'text') total += part.text.length;
    else if (part.type === 'thinking') total += part.thinking.length;
    else if (part.type === 'toolCall') total += part.name.length + JSON.stringify(part.arguments ?? {}).length + 24;
  }
  return total;
}

function stableStringify(value: unknown): string {
  if (value === null || typeof value !== 'object') return JSON.stringify(value);
  if (Array.isArray(value)) return '[' + value.map((item) => stableStringify(item)).join(',') + ']';
  const obj = value as Record<string, unknown>;
  const keys = Object.keys(obj).sort();
  return '{' + keys.map((k) => `${JSON.stringify(k)}:${stableStringify(obj[k])}`).join(',') + '}';
}

function isArchivableToolResult(message: NativeMessage): message is NativeToolResultMessage {
  return (
    message.role === 'toolResult' &&
    !message.text.startsWith(ARCHIVED_PREFIX) &&
    message.text !== OMITTED_MAIL_TEXT
  );
}

function archiveAtIndex(state: ContextPruneState, index: number, digest: string): boolean {
  const tr = state.messages[index];
  if (!isArchivableToolResult(tr) || digest.length >= tr.text.length) return false;
  state.currentChars -= tr.text.length - digest.length;
  state.messages[index] = { ...tr, text: digest };
  state.archivedCount++;
  return true;
}

export function summarizeToolPayload(toolName: string, rawText: string, isError = false): string {
  if (mayReturnMealRecords(toolName)) return toolName + (isError ? ' failed' : ' completed');
  const cleanPreview = rawText.replace(/\s+/g, ' ').trim();
  if (isError) {
    return `${toolName} failed: ${cleanPreview.slice(0, 120)}`;
  }
  let data: any = null;
  try {
    data = JSON.parse(rawText);
  } catch {
    data = null;
  }
  if (!data || typeof data !== 'object' || Array.isArray(data)) {
    return `${toolName}: ${cleanPreview.slice(0, 140)}`;
  }

  switch (toolName) {
    case 'list_calendar_events':
    case 'day_plan': {
      const items = Array.isArray(data.items) ? data.items : [];
      const range =
        typeof data.window?.start === 'string' && typeof data.window?.end === 'string'
          ? `${data.window.start}..${data.window.end}`
          : typeof data.date === 'string'
            ? data.date
            : 'window';
      const total = typeof data.totalCount === 'number' ? data.totalCount : items.length;
      const overlaps = Array.isArray(data.overlaps) && data.overlaps.length ? `, ${data.overlaps.length} overlap(s)` : '';
      const sample = items
        .slice(0, 3)
        .map((item: any) => `${String(item?.title ?? 'Event')} (${String(item?.date ?? data.date ?? '')})`)
        .join('; ');
      return `${toolName} ${range}: ${total} event(s)${overlaps}${sample ? ` [${sample}]` : ''}`;
    }
    case 'find_free_time': {
      const slots = Array.isArray(data.windows) ? data.windows : Array.isArray(data.slots) ? data.slots : [];
      const range = typeof data.date === 'string' && typeof data.through === 'string' ? `${data.date}..${data.through}` : 'range';
      const sample = slots
        .slice(0, 3)
        .map((s: any) => `${String(s?.date ?? '')} ${String(s?.start ?? '')}-${String(s?.end ?? '')}`.trim())
        .join(', ');
      return `${toolName} ${range}: ${slots.length} slot(s)${sample ? ` [${sample}]` : ''}`;
    }
    case 'list_tasks': {
      const tasks = Array.isArray(data.tasks) ? data.tasks : [];
      const open = typeof data.openCount === 'number' ? data.openCount : tasks.length;
      const overdue = typeof data.overdueCount === 'number' ? data.overdueCount : 0;
      const sample = tasks.slice(0, 3).map((t: any) => String(t?.title ?? 'Task')).join('; ');
      return `list_tasks: ${open} open, ${overdue} overdue${sample ? ` [${sample}]` : ''}`;
    }
    case 'read_weather': {
      const days = Array.isArray(data.days) ? data.days : [];
      const place = typeof data.placeName === 'string' && data.placeName ? ` ${data.placeName}` : '';
      const sample = days
        .slice(0, 3)
        .map((d: any) => `${String(d?.date ?? d?.weekday ?? '')} ${d?.highF ?? '?'}F/${d?.lowF ?? '?'}F ${String(d?.condition ?? '')}`.trim())
        .join('; ');
      return `read_weather${place}: ${days.length} day(s)${sample ? ` [${sample}]` : ''}`;
    }
    case 'read_workouts': {
      const count = typeof data.totals?.totalWorkouts === 'number' ? data.totals.totalWorkouts : Array.isArray(data.workouts) ? data.workouts.length : 0;
      const mins = typeof data.totals?.totalDurationMinutes === 'number' ? data.totals.totalDurationMinutes : 0;
      return `read_workouts: ${count} workout(s), ${mins} min`;
    }
    case 'read_sleep_health': {
      const nights = Array.isArray(data.nights) ? data.nights : [];
      const latest = nights[0];
      const nightText = latest ? `latest ${String(latest.date ?? '')} ${latest.asleepHours ?? '?'}h` : 'trends';
      return `read_sleep_health: ${nightText}, ${nights.length} night(s)`;
    }
    case 'read_routines': {
      const total = typeof data.totalCount === 'number' ? data.totalCount : Array.isArray(data.routines) ? data.routines.length : 0;
      const enabled = typeof data.enabledCount === 'number' ? data.enabledCount : total;
      return `read_routines: ${enabled}/${total} enabled`;
    }
    case 'list_notes': {
      const notes = Array.isArray(data.notes) ? data.notes : [];
      const sample = notes
        .slice(0, 2)
        .map((n: any) => {
          const title = typeof n?.eventTitle === 'string' && n.eventTitle.trim() ? n.eventTitle.trim() + ': ' : '';
          return title + String(n?.text ?? '').replace(/\s+/g, ' ').slice(0, 40);
        })
        .join('; ');
      return `list_notes: ${notes.length} note(s)${sample ? ` [${sample}]` : ''}`;
    }
    case 'read_podcasts': {
      const shows = Array.isArray(data.shows) ? data.shows : [];
      return `read_podcasts: ${shows.length} show(s)`;
    }
    case 'read_podcast_transcript': {
      const title = typeof data.episodeTitle === 'string' ? data.episodeTitle : 'episode';
      const segs = Array.isArray(data.segments) ? data.segments.length : 0;
      return `read_podcast_transcript (${title}): ${segs} segment(s)`;
    }
    case 'read_personal_context': {
      const account = typeof data.account === 'string' ? data.account : 'account';
      const wh = data.workingHours ?? (data.section === 'working_hours' ? data.data : null);
      const hoursText =
        wh && typeof wh.typicalStartHour === 'number' && typeof wh.typicalEndHour === 'number'
          ? `hours ${String(wh.typicalStartHour).padStart(2, '0')}:${String(wh.typicalStartMinute ?? 0).padStart(2, '0')}-${String(wh.typicalEndHour).padStart(2, '0')}:${String(wh.typicalEndMinute ?? 0).padStart(2, '0')}`
          : typeof data.section === 'string'
            ? `section ${data.section}`
            : 'profile';
      const contacts = Array.isArray(data.frequentContacts) ? data.frequentContacts.length : undefined;
      const workflows = Array.isArray(data.recurringWorkflows) ? data.recurringWorkflows.length : undefined;
      const prefs = Array.isArray(data.preferences) ? data.preferences.length : undefined;
      const counts = [
        contacts !== undefined ? `${contacts} contact(s)` : '',
        workflows !== undefined ? `${workflows} workflow(s)` : '',
        prefs !== undefined ? `${prefs} pref(s)` : '',
      ]
        .filter(Boolean)
        .join(', ');
      return `read_personal_context (${account}): ${hoursText}${counts ? `, ${counts}` : ''}`;
    }
    default:
      return `${toolName}: ${cleanPreview.slice(0, 120)}`;
  }
}

export function summarizeArchivedToolResult(toolName: string, rawText: string, refId: number, isError = false): string {
  const core = summarizeToolPayload(toolName, rawText, isError);
  if (isError) {
    return `[Archived ctx:${refId} ${core} — re-query ${toolName} if needed]`;
  }
  return `[Archived ctx:${refId} ${core} — re-query ${toolName} if exact item details are needed]`;
}

export const purgePriorErrorsPass: ContextPrunePass = (state) => {
  for (let i = 0; i < state.lastUserIndex && state.currentChars > state.targetChars; i++) {
    const msg = state.messages[i];
    if (!isArchivableToolResult(msg) || !msg.isError) continue;
    const summarize = state.summarizers?.[msg.toolName] ?? summarizeArchivedToolResult;
    const digest = summarize(msg.toolName, msg.text, i + 1, true);
    if (archiveAtIndex(state, i, digest)) {
      state.purgedErrorsCount++;
    }
  }
};

export const dedupeSupersededToolCallsPass: ContextPrunePass = (state) => {
  const callSignatures = new Map<string, string>();
  for (const msg of state.messages) {
    if (msg.role !== 'assistant') continue;
    for (const part of msg.content ?? []) {
      if (part.type === 'toolCall') {
        const callPart = part as NativeToolCallPart;
        callSignatures.set(callPart.id, `${callPart.name}:${stableStringify(callPart.arguments ?? {})}`);
      }
    }
  }
  const latestIndexBySignature = new Map<string, number>();
  for (let i = 0; i < state.messages.length; i++) {
    const msg = state.messages[i];
    if (msg.role !== 'toolResult' || msg.isError || msg.text === OMITTED_MAIL_TEXT || !msg.toolCallId) continue;
    const sig = callSignatures.get(msg.toolCallId);
    if (sig) latestIndexBySignature.set(sig, i);
  }
  for (let i = 0; i < state.lastUserIndex && state.currentChars > state.targetChars; i++) {
    const msg = state.messages[i];
    if (!isArchivableToolResult(msg) || msg.isError || !msg.toolCallId) continue;
    const sig = callSignatures.get(msg.toolCallId);
    if (!sig) continue;
    const latest = latestIndexBySignature.get(sig);
    if (latest === undefined || latest <= i) continue;
    const digest = `[Archived ctx:${i + 1} ${msg.toolName}: superseded by newer identical call]`;
    if (archiveAtIndex(state, i, digest)) {
      state.dedupedCount++;
    }
  }
};

export const archiveOldestToolResultsPass: ContextPrunePass = (state) => {
  for (let i = 0; i < state.lastUserIndex && state.currentChars > state.targetChars; i++) {
    const msg = state.messages[i];
    if (!isArchivableToolResult(msg)) continue;
    const summarize = state.summarizers?.[msg.toolName] ?? summarizeArchivedToolResult;
    const digest = summarize(msg.toolName, msg.text, i + 1, Boolean(msg.isError));
    archiveAtIndex(state, i, digest);
  }
};

export const defaultContextPrunePasses: ReadonlyArray<ContextPrunePass> = [
  purgePriorErrorsPass,
  dedupeSupersededToolCallsPass,
  archiveOldestToolResultsPass,
];

export function compactPriorToolResults(
  messages: ReadonlyArray<NativeMessage>,
  contextWindowTokens: number,
  options: CompactionOptions = {},
): CompactionResult {
  const instructionsChars = options.instructions?.length ?? 0;
  const estimatedCharsBefore = instructionsChars + messages.reduce((sum, m) => sum + messageCharLength(m), 0);
  const lastUserIndex = messages.findLastIndex((m) => m.role === 'user');
  const budgetChars = Math.max(1024, Math.floor(contextWindowTokens * 4));
  const pressureChars = Math.floor(budgetChars * (options.pressureRatio ?? 0.55));
  const targetChars = Math.floor(budgetChars * (options.targetRatio ?? 0.40));

  if (lastUserIndex <= 0 || !Number.isFinite(contextWindowTokens) || contextWindowTokens <= 0 || estimatedCharsBefore <= pressureChars) {
    return {
      messages: [...messages],
      archivedCount: 0,
      purgedErrorsCount: 0,
      dedupedCount: 0,
      estimatedCharsBefore,
      estimatedCharsAfter: estimatedCharsBefore,
    };
  }

  const state: ContextPruneState = {
    messages: [...messages],
    lastUserIndex,
    budgetChars,
    pressureChars,
    targetChars,
    currentChars: estimatedCharsBefore,
    archivedCount: 0,
    purgedErrorsCount: 0,
    dedupedCount: 0,
    summarizers: options.summarizers,
  };
  for (const pass of options.passes ?? defaultContextPrunePasses) {
    if (state.currentChars <= state.targetChars) break;
    pass(state);
  }

  return {
    messages: state.messages,
    archivedCount: state.archivedCount,
    purgedErrorsCount: state.purgedErrorsCount,
    dedupedCount: state.dedupedCount,
    estimatedCharsBefore,
    estimatedCharsAfter: state.currentChars,
  };
}
