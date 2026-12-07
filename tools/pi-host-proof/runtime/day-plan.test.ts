import assert from 'node:assert/strict';
import test from 'node:test';
import type { Message } from '@earendil-works/pi-ai';
import { canPresentDayPlan, dayPlanToolResponse, priorDayPlanModelOutput, requestsDayPlan } from './day-plan.ts';

const agenda = {
  date: '2026-12-07',
  timeZone: 'America/New_York',
  isComplete: true,
  hasMore: false,
  items: [
    { title: 'Project review', kind: 'event', start: '2026-12-07T13:00:00Z', end: '2026-12-07T13:30:00Z' },
    { title: 'Annual reminder', kind: 'allDay', start: '2026-12-07T05:00:00Z' },
    { title: 'Pick up supplies', kind: 'task', hasScheduledTime: false, start: '2026-12-07T05:00:00Z' },
  ],
};

test('standalone calendar requests can show the agenda while contextual reads continue to an answer', () => {
  for (const prompt of ['Show my day plan', 'What is going on tomorrow?', 'What’s on my schedule today?']) {
    assert.equal(requestsDayPlan(prompt), true, prompt);
  }
  for (const prompt of [
    'What was my last email about the schedule?',
    'Show me my schedule and reminders',
    'When is the review on my calendar?',
    'Find a note called "Show my day plan"',
    'Move the event on my calendar',
    'Give me a briefing on my calendar and reminders',
    'Do I have any conflicts on my calendar?',
  ]) {
    assert.equal(requestsDayPlan(prompt), false, prompt);
  }

  const explicit = dayPlanToolResponse(agenda, true);
  const contextual = dayPlanToolResponse(agenda, false);
  assert.deepEqual(explicit.control, { terminate: true });
  assert.deepEqual(JSON.parse(explicit.details.agenda!), agenda);
  assert.equal(contextual.control, undefined);
  assert.equal(contextual.details.agenda, null);
  assert.deepEqual(explicit.output, contextual.output);
});

test('a tool in progress can present a direct answer without counting its placeholder as another read', () => {
  const user: Message = { role: 'user', content: 'Show my calendar today', timestamp: 0 };
  const pending: Message = {
    role: 'toolResult', toolCallId: 'plan', toolName: 'day_plan', isError: true,
    details: { reason: 'missing_result' }, content: [{ type: 'text', text: 'Still reading' }], timestamp: 1,
  };
  const prior: Message = {
    role: 'toolResult', toolCallId: 'mail', toolName: 'read_mail_thread', isError: false,
    content: [{ type: 'text', text: 'Found a thread' }], timestamp: 1,
  };
  assert.equal(canPresentDayPlan([user, pending], 'plan'), true);
  assert.equal(canPresentDayPlan([user, prior, pending], 'plan'), false);
  assert.equal(canPresentDayPlan([{ ...user, content: 'Find the last email about my calendar' }, pending], 'plan'), false);
});

test('model output carries local clock ranges and leaves the canonical instants in agenda details', () => {
  const output = dayPlanToolResponse(agenda, true).output[0].text;
  const read = JSON.parse(output);
  assert.equal(read.timeZone, 'America/New_York');
  assert.deepEqual(read.items.map((item: { time: string }) => item.time), ['8:00 AM EST – 8:30 AM EST', 'All day', 'Any time']);
  assert.equal(output.includes('13:00'), false);
  assert.equal(priorDayPlanModelOutput(JSON.stringify(agenda)), output);
  assert.equal(priorDayPlanModelOutput(output), output);
});

test('local ranges keep overnight dates, daylight-saving folds and travel timezones', () => {
  const fold = {
    ...agenda,
    date: '2026-11-01',
    items: [{ title: 'Maintenance', kind: 'event', start: '2026-11-01T05:30:00Z', end: '2026-11-01T06:30:00Z' }],
  };
  assert.equal(JSON.parse(priorDayPlanModelOutput(JSON.stringify(fold))).items[0].time, '1:30 AM EDT – 1:30 AM EST');

  const flight = {
    ...agenda,
    items: [{ title: 'Flight', kind: 'event', start: '2026-12-08T01:00:00Z', end: '2026-12-08T08:00:00Z',
              startTimeZone: 'America/New_York', endTimeZone: 'Europe/London' }],
  };
  const item = JSON.parse(priorDayPlanModelOutput(JSON.stringify(flight))).items[0];
  assert.equal(item.time, '8:00 PM EST – 2026-12-08 3:00 AM EST');
  assert.equal(item.departure, '8:00 PM EST');
  assert.equal(item.arrival, '2026-12-08 8:00 AM GMT');
});
