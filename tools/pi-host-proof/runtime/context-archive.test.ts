import assert from 'node:assert/strict';
import test from 'node:test';
import {
  compactPriorToolResults,
  summarizeToolPayload,
  summarizeArchivedToolResult,
  type ContextPrunePass,
} from './context-archive.ts';
import type { NativeMessage } from './types.ts';

test('food records and native error previews stay out of archived conversation text', () => {
  for (const name of ['nutrition_view', 'filter_nutrition', 'prepare_meal_copy', 'read_nutrients']) {
    for (const error of [true, false]) {
      for (const raw of ['private ingredient', '{"meal":"private ingredient"}']) {
        for (const text of [summarizeToolPayload(name, raw, error), summarizeArchivedToolResult(name, raw, 2, error)]) {
          assert.ok(text.includes(name));
          assert.ok(!text.includes('private ingredient'));
        }
      }
    }
  }
});

test('compactPriorToolResults leaves short sessions untouched and preserves active-turn results under pressure', () => {
  const shortMessages: NativeMessage[] = [
    { role: 'user', text: 'What is my December schedule?' },
    { role: 'assistant', content: [{ type: 'toolCall', id: 'c1', name: 'list_calendar_events', arguments: { startDate: '2026-12-01' } }] },
    { role: 'toolResult', toolCallId: 'c1', toolName: 'list_calendar_events', text: JSON.stringify({ totalCount: 2, items: [{ title: 'Standup', date: '2026-12-01' }] }) },
    { role: 'assistant', content: [{ type: 'text', text: 'You have Standup on Dec 1.' }] },
    { role: 'user', text: 'Where is it?' },
  ];

  const untouched = compactPriorToolResults(shortMessages, 32768, { instructions: 'System' });
  assert.equal(untouched.archivedCount, 0);
  assert.equal(untouched.purgedErrorsCount, 0);
  assert.equal(untouched.dedupedCount, 0);
  assert.deepEqual(untouched.messages, shortMessages);

  const bulkyEvents = Array.from({ length: 30 }, (_, idx) => ({
    title: `Planning Sync ${idx}`,
    date: `2026-12-${String((idx % 28) + 1).padStart(2, '0')}`,
    start: '10:00',
    end: '11:00',
    location: 'Conference Room Alpha North Building Floor 4',
  }));
  const multiTurnMessages: NativeMessage[] = [
    { role: 'user', text: 'Show all December events' },
    { role: 'assistant', content: [{ type: 'toolCall', id: 'p1', name: 'list_calendar_events', arguments: { startDate: '2026-12-01', endDate: '2026-12-31' } }] },
    {
      role: 'toolResult',
      toolCallId: 'p1',
      toolName: 'list_calendar_events',
      text: JSON.stringify({ window: { start: '2026-12-01', end: '2026-12-31' }, totalCount: 30, overlaps: [{ firstTitle: 'A', secondTitle: 'B', date: '2026-12-04' }], items: bulkyEvents }),
    },
    { role: 'assistant', content: [{ type: 'text', text: 'Listed 30 December events.' }] },
    { role: 'user', text: 'Check this week weather too' },
    { role: 'assistant', content: [{ type: 'toolCall', id: 'p2', name: 'read_weather', arguments: { period: 'week' } }] },
    {
      role: 'toolResult',
      toolCallId: 'p2',
      toolName: 'read_weather',
      text: JSON.stringify({
        placeName: 'Harbor Point',
        days: Array.from({ length: 7 }, (_, i) => ({ date: `2026-12-0${i + 1}`, highF: 50 + i, lowF: 38, condition: 'Clear skies and breezy afternoon' })),
      }),
    },
    { role: 'assistant', content: [{ type: 'text', text: 'Clear weather this week.' }] },
    { role: 'user', text: 'Check free time on 2026-12-04' },
    { role: 'assistant', content: [{ type: 'toolCall', id: 'cur1', name: 'find_free_time', arguments: { date: '2026-12-04' } }] },
    {
      role: 'toolResult',
      toolCallId: 'cur1',
      toolName: 'find_free_time',
      text: JSON.stringify({ date: '2026-12-04', through: '2026-12-04', windows: [{ date: '2026-12-04', start: '14:00', end: '16:00' }] }),
    },
  ];

  const compacted = compactPriorToolResults(multiTurnMessages, 2048, { instructions: 'System instructions' });
  assert.ok(compacted.archivedCount >= 1);
  assert.ok(compacted.estimatedCharsAfter < compacted.estimatedCharsBefore);
  const firstArchived = compacted.messages[2];
  assert.equal(firstArchived.role, 'toolResult');
  assert.match((firstArchived as any).text, /^\[Archived ctx:3 list_calendar_events 2026-12-01\.\.2026-12-31: 30 event\(s\), 1 overlap\(s\)/);
  assert.match((firstArchived as any).text, /re-query list_calendar_events/);
  assert.deepEqual(compacted.messages.at(-1), multiTurnMessages.at(-1));
});

test('compactPriorToolResults prioritizes prior error purging and superseded identical tool dedup before unique reads', () => {
  const uniquePayload = JSON.stringify({
    tasks: Array.from({ length: 12 }, (_, i) => ({ title: `Unique task item #${i + 1} for compliance checklist` })),
    openCount: 12,
    overdueCount: 2,
  });
  const longError = 'Error: temporary calendar sync timeout while reading remote calendar chunk '.repeat(8);
  const oldCalendarPayload = JSON.stringify({
    window: { start: '2026-12-01', end: '2026-12-07' },
    items: Array.from({ length: 24 }, (_, i) => ({ title: `Standup ${i}`, date: '2026-12-02', start: '09:00', end: '09:30' })),
  });
  const newerCalendarPayload = JSON.stringify({
    window: { start: '2026-12-01', end: '2026-12-07' },
    items: Array.from({ length: 24 }, (_, i) => ({ title: `Standup ${i}`, date: '2026-12-02', start: '09:00', end: '09:30' })),
  });

  const messages: NativeMessage[] = [
    { role: 'user', text: 'List my tasks' },
    { role: 'assistant', content: [{ type: 'toolCall', id: 't1', name: 'list_tasks', arguments: {} }] },
    { role: 'toolResult', toolCallId: 't1', toolName: 'list_tasks', text: uniquePayload },
    { role: 'user', text: 'Check week 1 calendar' },
    { role: 'assistant', content: [{ type: 'toolCall', id: 'c_old', name: 'list_calendar_events', arguments: { endDate: '2026-12-07', startDate: '2026-12-01' } }] },
    { role: 'toolResult', toolCallId: 'c_old', toolName: 'list_calendar_events', text: oldCalendarPayload },
    { role: 'user', text: 'Check weather' },
    { role: 'assistant', content: [{ type: 'toolCall', id: 'err1', name: 'read_weather', arguments: { period: 'today' } }] },
    { role: 'toolResult', toolCallId: 'err1', toolName: 'read_weather', text: longError, isError: true },
    { role: 'user', text: 'Re-check week 1 calendar' },
    { role: 'assistant', content: [{ type: 'toolCall', id: 'c_new', name: 'list_calendar_events', arguments: { startDate: '2026-12-01', endDate: '2026-12-07' } }] },
    { role: 'toolResult', toolCallId: 'c_new', toolName: 'list_calendar_events', text: newerCalendarPayload },
  ];

  const result = compactPriorToolResults(messages, 1350, { pressureRatio: 0.65, targetRatio: 0.65 });
  assert.equal(result.purgedErrorsCount, 1);
  assert.equal(result.dedupedCount, 1);
  assert.equal((result.messages[2] as any).text, uniquePayload);
  assert.match((result.messages[5] as any).text, /^\[Archived ctx:6 list_calendar_events: superseded by newer identical call\]$/);
  assert.match((result.messages[8] as any).text, /^\[Archived ctx:9 read_weather failed:/);
  assert.equal((result.messages[11] as any).text, newerCalendarPayload);
});

test('compactPriorToolResults supports pluggable passes and custom tool summarizers', () => {
  const customPass: ContextPrunePass = (state) => {
    for (let i = 0; i < state.lastUserIndex; i++) {
      const m = state.messages[i];
      if (m.role === 'toolResult' && m.toolName === 'list_notes') {
        state.messages[i] = { ...m, text: '[Custom pruned note]' };
        state.archivedCount++;
        state.currentChars -= m.text.length - '[Custom pruned note]'.length;
      }
    }
  };
  const messages: NativeMessage[] = [
    { role: 'user', text: 'Read notes' },
    { role: 'assistant', content: [{ type: 'toolCall', id: 'n1', name: 'list_notes', arguments: {} }] },
    { role: 'toolResult', toolCallId: 'n1', toolName: 'list_notes', text: JSON.stringify({ notes: [{ id: '1', text: 'Long text '.repeat(150) }] }) },
    { role: 'user', text: 'Now check weather' },
  ];
  const custom = compactPriorToolResults(messages, 512, { passes: [customPass] });
  assert.equal((custom.messages[2] as any).text, '[Custom pruned note]');

  const withSummarizer = compactPriorToolResults(messages, 512, {
    summarizers: { list_notes: (_name, _raw, ref) => `[Archived ctx:${ref} custom-notes]` },
  });
  assert.equal((withSummarizer.messages[2] as any).text, '[Archived ctx:3 custom-notes]');
});

test('summarizeArchivedToolResult formats task, weather, routine, personal context, and error outputs concisely', () => {
  const taskDigest = summarizeArchivedToolResult('list_tasks', JSON.stringify({ openCount: 4, overdueCount: 1, tasks: [{ title: 'Submit claim' }] }), 2);
  assert.match(taskDigest, /list_tasks: 4 open, 1 overdue \[Submit claim\]/);
  const pcDigest = summarizeArchivedToolResult(
    'read_personal_context',
    JSON.stringify({
      account: 'noor@plan.example',
      workingHours: { typicalStartHour: 9, typicalStartMinute: 0, typicalEndHour: 17, typicalEndMinute: 30 },
      frequentContacts: [{ email: 'sam.rivera@plan.example' }],
      recurringWorkflows: [{ title: 'Standup' }],
      preferences: [{ id: 'p1', text: 'Mornings' }],
    }),
    3,
  );
  assert.match(pcDigest, /read_personal_context \(noor@plan\.example\): hours 09:00-17:30, 1 contact\(s\), 1 workflow\(s\), 1 pref\(s\)/);
  const errDigest = summarizeArchivedToolResult('read_weather', 'Location unavailable', 5, true);
  assert.match(errDigest, /read_weather failed: Location unavailable/);
});
