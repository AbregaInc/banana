import type { Message } from '@earendil-works/pi-ai';
import { hideQuotedData } from './request-language.ts';

type AgendaRecord = Record<string, unknown>;

function isRecord(value: unknown): value is AgendaRecord {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

export function parseDayPlan(value: unknown): AgendaRecord | undefined {
  return isRecord(value) && typeof value.date === 'string' && typeof value.timeZone === 'string' && Array.isArray(value.items)
    ? value
    : undefined;
}

export function requestsDayPlan(input: string): boolean {
  const words = hideQuotedData(input);
  if (/\b(?:mail|e-?mails?|inbox|messages?|threads?|briefing|notes?|reminders?|tasks?|weather|free time|availability|conflicts?|overlaps?)\b/i.test(words)) return false;
  const showsSchedule = /^\s*(?:(?:please|can you|could you|would you)\s+)*(?:show|list|give me|pull up|what(?:['’]s| is)\s+on)\b/i.test(words);
  return (showsSchedule && /\b(?:calendar|schedule|agenda|day plan)\b/i.test(words))
    || /\bwhat(?:['’]s| is)\s+(?:going on|on|happening|planned)\s+(?:for\s+)?(?:today|tomorrow|yesterday)\b/i.test(words);
}

export function canPresentDayPlan(messages: readonly Message[], callId: string): boolean {
  const userIndex = messages.findLastIndex((message) => message.role === 'user');
  const user = messages[userIndex];
  if (user?.role !== 'user') return false;
  const input = typeof user.content === 'string' ? user.content
    : user.content.map((part) => part.type === 'text' ? part.text : '').join(' ');
  if (!requestsDayPlan(input)) return false;

  return !messages.slice(userIndex + 1).some((message) =>
    (message.role === 'toolResult' && message.toolCallId !== callId)
    || (message.role === 'assistant' && message.content.some((part) => part.type === 'toolCall' && part.id !== callId)),
  );
}

function localClock(timeZone: string, agendaDate: string): ((instant: string) => string | undefined) | undefined {
  let formatter: Intl.DateTimeFormat;
  try {
    formatter = new Intl.DateTimeFormat('en-US', {
      timeZone, year: 'numeric', month: '2-digit', day: '2-digit',
      hour: 'numeric', minute: '2-digit', hour12: true, timeZoneName: 'short',
    });
  } catch {
    return undefined;
  }
  return (instant) => {
    const date = new Date(instant);
    if (!Number.isFinite(date.getTime()) || !/(?:Z|[+-]\d{2}:\d{2})$/.test(instant)) return undefined;
    const fields = Object.fromEntries(formatter.formatToParts(date).map(({ type, value }) => [type, value]));
    const day = `${fields.year}-${fields.month}-${fields.day}`;
    const clock = `${fields.hour}:${fields.minute} ${fields.dayPeriod} ${fields.timeZoneName}`;
    return day === agendaDate ? clock : `${day} ${clock}`;
  };
}

export function dayPlanModelOutput(agenda: AgendaRecord): string {
  const { updatedAt: _updatedAt, items, ...rest } = agenda;
  const date = String(agenda.date);
  const timeZone = String(agenda.timeZone);
  const clock = localClock(timeZone, date);
  const itemsForModel = (Array.isArray(items) ? items : []).filter(isRecord).map((item) => {
    const { start, end, startTimeZone, endTimeZone, ...fields } = item;
    if (item.kind === 'allDay') return { ...fields, time: 'All day' };
    if (item.hasScheduledTime === false) return { ...fields, time: 'Any time' };
    const localStart = typeof start === 'string' ? clock?.(start) : undefined;
    const localEnd = typeof end === 'string' ? clock?.(end) : undefined;
    const hasSourceZones = typeof startTimeZone === 'string' && startTimeZone && typeof endTimeZone === 'string' && endTimeZone && startTimeZone !== endTimeZone;
    const departure = hasSourceZones && typeof start === 'string' ? localClock(startTimeZone, date)?.(start) : undefined;
    const arrival = hasSourceZones && typeof end === 'string' ? localClock(endTimeZone, date)?.(end) : undefined;
    return {
      ...fields,
      time: localStart && localEnd && localStart !== localEnd ? `${localStart} – ${localEnd}` : localStart ?? 'Time unavailable',
      ...(departure && arrival ? { departure, arrival } : {}),
    };
  });
  return JSON.stringify({ ...rest, items: itemsForModel });
}

export function readDayPlan(text: string): AgendaRecord | undefined {
  try {
    return parseDayPlan(JSON.parse(text));
  } catch {
    return undefined;
  }
}

export function priorDayPlanModelOutput(text: string): string {
  const agenda = readDayPlan(text);
  if (agenda && (agenda.items as unknown[]).some((item) => isRecord(item) && typeof item.start === 'string')) {
    return dayPlanModelOutput(agenda);
  }
  return text;
}

export function dayPlanToolResponse(value: unknown, showAgenda: boolean) {
  const agenda = parseDayPlan(value);
  const output = [{ type: 'text' as const, text: agenda ? dayPlanModelOutput(agenda) : JSON.stringify(value) }];
  if (agenda && showAgenda) {
    return { output, details: { agenda: JSON.stringify(agenda) }, control: { terminate: true as const } };
  }
  return { output, details: { agenda: null } };
}
