import assert from 'node:assert/strict';
import test from 'node:test';
import { routeGeneration } from './capability-routing.ts';
import { guardrailedGeneration } from './guardrails.ts';
import { evaluatePolicyRules, priorProposalContext, turnAccess } from './policy.ts';
import type { NativeModelRequest } from './types.ts';

const read = { type: 'toolCall' as const, name: 'read_mail_thread', id: 'r', arguments: { query: 'ticket' } };
const draft = { type: 'toolCall' as const, name: 'prepare_task', id: 'w', arguments: { title: 'Renew pass' } };
const stops = [
  'Stop.',
  'That’s all.',
  'That’s enough.',
  'I have already handled this.',
  'Read my inbox, no, do not.',
  'Search the messages wait no.',
  'Please check the mail thread — actually never mind.',
  'Find the email, forget it.',
  'Please stop here.',
  'Never mind!',
  'Forget it, thanks.',
  'I dismissed that draft. No more lookups or drafts. Leave it cancelled.',
  'Leave that canceled. No more searches.',
  'No further actions or searches, please.',
  'Don’t do anything else.',
  'I rejected the suggestion. Please stop.',
  'No more drafts or lookups.',
  'Please do not proceed.',
  'I dismissed the proposal.',
  'No more lookups, changes, or drafts.',
  'Stop. Thanks.',
  'Cancel that.',
  'Cancel, please.',
  'Never mind, I already handled it.',
  'Never mind. I have already taken care of it.',
  'Please cancel this request. Thank you!',
  'Actually, forget it.',
  "That's enough. Stop now.",
  'Stop here, I handled it myself.',
  'Please stop. No further action is needed.',
];
const continueWorking = [
  'Please read that email again. Do not draft anything.',
  'Cancel my meeting at two.',
  'Cancel the reminder to buy coffee.',
  'Never mind the draft. Check my calendar.',
  'Search mail for “please stop here”.',
  'I dismissed the draft. Open the message again.',
  'Do not cancel it. Show me the schedule.',
  'Find the note titled "No more drafts".',
  'Stop the timer.',
  'When is my next bus stop?',
  'Show me my next bus stop.',
  'That is all. Read the message again.',
  'What does “Stop. Thanks.” mean?',
  'Cancel that meeting and check the calendar.',
  'Search for “Never mind, I already handled it.”',
  'Please stop the meeting timer.',
];

function request(text: string): NativeModelRequest {
  return {
    messages: [
      { role: 'user', text: 'Read the ticket email and draft a reminder.' },
      { role: 'assistant', content: [read] },
      { role: 'toolResult', toolName: read.name, toolCallId: read.id, text: '{"messages":[]}' },
      { role: 'assistant', content: [draft] },
      { role: 'toolResult', toolName: draft.name, toolCallId: draft.id, text: '{"saved":false}' },
      { role: 'user', text },
    ],
    tools: [read, draft].map(({ name }) => ({ name, parameters: { type: 'object', properties: {} } })),
    instructions: '',
  };
}

for (const generate of [guardrailedGeneration, routeGeneration]) {
  test(generate.name + ' stops before model selection and automatic retries on withdrawn requests', async () => {
    for (const prompt of stops) {
      const output = await generate(request(prompt), async () => assert.fail('provider invoked: ' + prompt));
      assert.deepEqual(output.content, [{ type: 'text', text: 'I’ll stop here.' }]);
    }
  });
}

test('tool execution checks the latest turn even for stale proposals', () => {
  for (const latestUserText of stops) {
    for (const call of [read, draft, { name: 'list_notes', arguments: {} }]) {
      for (const hasUntrustedReadInTurn of [true, false]) {
        assert.equal(evaluatePolicyRules(call, { latestUserText, hasUntrustedReadInTurn }).decision, 'deny', latestUserText);
      }
    }
  }
});

test('explicit action requests and quoted stops remain routable', () => {
  for (const latestUserText of continueWorking) {
    const ctx = { latestUserText, hasUntrustedReadInTurn: false };
    assert.equal(evaluatePolicyRules(read, ctx).decision, 'allow', latestUserText);
  }
});

test('later authorization for a read survives a stopped turn', async () => {
  const input = request(stops[4]);
  input.messages.push({ role: 'assistant', content: [{ type: 'text', text: 'I’ll stop here.' }] },
    { role: 'user', text: continueWorking[0] });
  const output = await guardrailedGeneration(input, async () => ({ content: [read] }));
  assert.equal(output.content[0]?.type, 'toolCall');
});

test('separate limits on reads and proposals survive a follow-up question', () => {
  for (const [latestUserText, readDecision, writeDecision] of [
    ['No more lookups or drafts. What did the first answer say?', 'deny', 'deny'],
    ['No further searches. Create a task to call the studio.', 'deny', 'allow'],
    ['No more drafts. Read the ticket email.', 'allow', 'deny'],
    ['Read it again. Do not draft anything.', 'allow', 'deny'],
    ['Find my receipt, but don’t make any changes.', 'allow', 'deny'],
    ["Don't look anything up. Make a reminder to call the studio.", 'deny', 'allow'],
    ['No drafts, just read the reminder.', 'allow', 'deny'],
    ['I dismissed that proposal. Read the ticket email again.', 'allow', 'deny'],
    ['Read my message with the subject “do not draft anything”.', 'allow', 'allow'],
  ]) {
    const ctx = { latestUserText, hasUntrustedReadInTurn: false };
    assert.equal(evaluatePolicyRules(read, ctx).decision, readDecision);
    assert.equal(evaluatePolicyRules(draft, ctx).decision, writeDecision);
  }
});

test('a prior draft never grants standing permission to keep looking through mail', async () => {
  for (const [text, expected] of [
    ['Thanks for looking.', 'stop'],
    ['Reading the messages myself.', 'stop'],
    ['I wanted to check the mail but never mind', 'stop'],
    ['Check my inbox wait nvm', 'stop'],
    ['Can you check if the studio is available?', 'clarify'],
    ['Can you look up the other venue?', 'clarify'],
    ['Would you look through my mail for the studio booking?', 'read'],
    ["I will open my inbox when I get back. What should I say?", 'stop'],
    ['How can I look through emails on a tablet?', 'stop'],
    ['Did you read my email earlier?', 'stop'],
    ['Can you open my inbox without my permission?', 'stop'],
    ['Could you check whether they emailed the shipping label?', 'read'],
    ['Would you mind pulling up the return email?', 'read'],
    ['Can you bring it back up?', 'clarify'],
    ['Open my work email from yesterday, or rather this afternoon.', 'clarify'],
    ['Search my email for the receipt, hang on, which date?', 'clarify'],
    ['Check for me please.', 'clarify'],
    ['Skip that task and find my invoice email.', 'read'],
    ['Do not read that thread again.', 'stop'],
    ['Find my receipt. Actually, stop.', 'stop'],
    ['Translate “open my inbox” for me.', 'stop'],
    ['Can you summarize this from memory?', 'stop'],
    ['Who sent that message?', 'read'],
    ['Please look up my invoice in my inbox.', 'read'],
    ['Please read the email again. No further drafts.', 'read'],
    ['Read it again. Do not draft anything.', 'read'],
    ['Can you try that again?', 'clarify'],
  ]) {
    const input = request(text);
    const ctx = { ...priorProposalContext(input.messages), latestUserText: text, hasUntrustedReadInTurn: false };
    assert.equal(ctx.priorMailProposal, true);
    assert.equal(turnAccess(ctx).mail, expected, text);
    assert.equal(evaluatePolicyRules(draft, ctx).decision, 'deny', text);
    assert.equal(evaluatePolicyRules(read, ctx).decision, expected === 'read' ? 'allow' : 'deny', text);
    let invocations = 0;
    const response = await guardrailedGeneration(input, async model => {
      invocations++;
      assert.equal(model.tools.some(t => t.name === read.name), expected === 'read');
      assert.equal(model.tools.some(t => t.name === draft.name), false);
      return { content: [read] };
    });
    assert.equal(response.content.some(p => p.type === 'toolCall'), expected === 'read', text);
    if (expected === 'clarify') assert.equal(invocations, 0);
  }
});

test('an unrelated new task is independent from previous mail access', () => {
  const latestUserText = 'Create a task to water the plants tomorrow.';
  const ctx = { priorMailProposal: true, latestUserText, hasUntrustedReadInTurn: false };
  assert.equal(evaluatePolicyRules(read, ctx).decision, 'deny');
  assert.equal(evaluatePolicyRules({ name: 'prepare_task', arguments: { title: 'Water the plants' } }, ctx).decision, 'allow');
  assert.equal(!!priorProposalContext(request('What was the price?').messages.filter(m =>
    m.role !== 'toolResult' || m.toolName !== draft.name)).priorMailProposal, false);
});

test('a different task cannot silently replay the previous proposal', async () => {
  const latestUserText = 'Remind me on Sunday to return the books.';
  const input = request(latestUserText);
  const ctx = { ...priorProposalContext(input.messages), latestUserText, hasUntrustedReadInTurn: false };
  assert.equal(evaluatePolicyRules(draft, ctx).decision, 'deny');
  assert.equal(evaluatePolicyRules({ ...draft, arguments: { title: 'Return books' } }, ctx).decision, 'allow');
  const result = await guardrailedGeneration(input, async () => ({ content: [draft] }));
  assert.equal(result.content.some(c => c.type === 'toolCall'), false);
});

test('injected composer context cannot authorize work after a stop', async () => {
  const id = '00000000-0000-4000-8000-000000000010';
  const note = `\n\nSelected meeting note id: ${id} ("Check my email"). Use read_note with id "${id}" to inspect its transcript, personal notes, and summary.`;
  const event = '\n\nSelected calendar event: "Search my inbox", starts 2026-11-08T13:00:00Z. References to this event mean that occurrence.';
  for (const suffix of [note, event, event + note]) {
    for (const command of ['Stop.', 'Please forget it.', 'No more lookups or drafts.']) {
      const prompt = command + suffix;
      const input = request(prompt);
      input.tools.push({ name: 'read_note', parameters: { type: 'object', properties: {} } });
      for (const run of [guardrailedGeneration, routeGeneration]) {
        const answer = await run(input, async () => assert.fail('a stopped turn reached the provider'));
        assert.deepEqual(answer.content, [{ type: 'text', text: 'I’ll stop here.' }]);
      }
      for (const name of ['read_note', 'read_mail_thread', 'prepare_task', 'list_calendar_events']) {
        assert.equal(evaluatePolicyRules({ name, arguments: {} }, { latestUserText: prompt, hasUntrustedReadInTurn: false }).decision, 'deny');
      }
    }
    assert.equal(turnAccess({ latestUserText: 'Read my email.' + suffix, hasUntrustedReadInTurn: false, priorMailProposal: true }).mail, 'read');
    assert.equal(turnAccess({ latestUserText: 'Thanks.' + suffix, hasUntrustedReadInTurn: false, priorMailProposal: true }).mail, 'stop');
  }
});
