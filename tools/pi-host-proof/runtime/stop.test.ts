import assert from 'node:assert/strict';
import test from 'node:test';
import { routeGeneration } from './capability-routing.ts';
import { guardrailedGeneration } from './guardrails.ts';
import { evaluatePolicyRules, nativeUserMessage, priorProposalContext, turnAccess, withGenerationPolicy } from './policy.ts';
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
  for (const [text, expected, query, mailbox] of [
    ['Thanks for looking.', 'stop'],
    ['Reading the messages myself.', 'stop'],
    ['I wanted to check the mail but never mind', 'stop'],
    ['Check my inbox wait nvm', 'stop'],
    ['Can you check if the studio is available?', 'clarify'],
    ['Can you look up the other venue?', 'clarify'],
    ['Would you look through my mail for the studio booking?', 'read', 'studio booking'],
    ["I will open my inbox when I get back. What should I say?", 'stop'],
    ['How can I look through emails on a tablet?', 'stop'],
    ['Did you read my email earlier?', 'stop'],
    ['Can you open my inbox without my permission?', 'stop'],
    ['Could you check whether they emailed the shipping label?', 'read', 'shipping label'],
    ['Would you mind pulling up the return email?', 'read', 'return'],
    ['Can you bring it back up?', 'clarify'],
    ['Open my work email from yesterday, or rather this afternoon.', 'clarify'],
    ['Search my email for the receipt, hang on, which date?', 'clarify'],
    ['Check for me please.', 'clarify'],
    ['Skip that task and find my invoice email.', 'read', 'invoice'],
    ['Do not read that thread again.', 'stop'],
    ['Find my receipt. Actually, stop.', 'stop'],
    ['Translate “open my inbox” for me.', 'stop'],
    ['Can you summarize this from memory?', 'stop'],
    ['Who sent that message?', 'read'],
    ['Please look up my invoice in my inbox.', 'read', 'invoice', 'inbox'],
    ['Please read the email again. No further drafts.', 'read'],
    ['Read it again. Do not draft anything.', 'read'],
    ['Can you try that again?', 'clarify'],
  ]) {
    const input = request(text);
    const ctx = { ...priorProposalContext(input.messages), latestUserText: text, hasUntrustedReadInTurn: false };
    assert.equal(ctx.priorMailProposal, true);
    assert.equal(turnAccess(ctx).mail, expected, text);
    assert.equal(evaluatePolicyRules(draft, ctx).decision, 'deny', text);
    const desired = query ? { ...read, arguments: { query, ...(mailbox ? { mailbox } : {}) } } : read;
    if (query) {
      assert.equal(evaluatePolicyRules(read, ctx).decision, 'deny', text);
      const stale = await guardrailedGeneration(input, async () => ({ content: [read] }));
      assert.equal(stale.content.some(p => p.type === 'toolCall'), false, text);
    }
    assert.equal(evaluatePolicyRules(desired, ctx).decision, expected === 'read' ? 'allow' : 'deny', text);
    let invocations = 0;
    const response = await guardrailedGeneration(input, async model => {
      invocations++;
      assert.equal(model.tools.some(t => t.name === read.name), expected === 'read');
      assert.equal(model.tools.some(t => t.name === draft.name), false);
      return { content: [desired] };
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

function afterLookup(text: string): NativeModelRequest {
  const input = request(text);
  input.messages.splice(3, 2, { role: 'assistant', content: [{ type: 'text', text: 'I found the message.' }] });
  input.messages[0] = { role: 'user', text: 'Read my ticket email.' };
  return input;
}

const refusals = [
  'Do not open that email again.',
  "Don't reopen it.",
  'Leave that email closed, please.',
  'Read nothing else in my inbox.',
  'I changed my mind about looking up the expiry date.',
  'Keep out of my messages. Remind me to renew the pass tomorrow.',
  'I will check the thread myself.',
  'No need to open any more messages.',
  'Only use what you already saw.',
];

test('model selection, recovery and actual dispatch respect a withdrawal after a read without a proposal', async () => {
  for (const text of refusals) {
    const input = afterLookup(text);
    const ctx = { ...priorProposalContext(input.messages), latestUserText: text, hasUntrustedReadInTurn: false };
    for (const name of ['read_mail_thread', 'search_mail', 'read_mail_inbox', 'read_mail_attachments']) {
      assert.equal(evaluatePolicyRules({ name, arguments: {} }, ctx).decision, 'deny', text);
    }
    for (const run of [guardrailedGeneration, routeGeneration]) {
      for (const stale of [false, true]) {
        const result = await run(input, async model => {
          assert.equal(model.tools.some(t => t.name === read.name), false, text);
          return { content: stale ? [read] : [{ type: 'text', text: 'Understood.' }] };
        });
        assert.equal(result.content.some(p => p.type === 'toolCall'), false, text);
      }
    }
  }
});

test('restrictions on mail apply without a proposal and cannot be bypassed with a mail action', () => {
  for (const latestUserText of ['Do not open my inbox.', 'Keep my email closed.', 'Read nothing in the mailbox.']) {
    for (const name of ['read_mail_thread', 'prepare_mail_reply', 'prepare_mail_triage', 'prepare_event_from_email']) {
      const ctx = { latestUserText, hasUntrustedReadInTurn: false };
      assert.equal(evaluatePolicyRules({ name, arguments: {} }, ctx).decision, 'deny', latestUserText);
    }
  }
});

test('a previous read never forces mail recovery for a different task', async () => {
  for (const text of ['Remind me to renew the pass.', 'Start a workout.', 'Explain “open my email again” in French.']) {
    const input = afterLookup(text);
    const ctx = { ...priorProposalContext(input.messages), latestUserText: text, hasUntrustedReadInTurn: false };
    assert.equal(evaluatePolicyRules(read, ctx).decision, 'deny', text);
    let calls = 0;
    await guardrailedGeneration(input, async model => {
      calls++;
      assert.equal(model.tools.some(t => t.name === read.name), false, text);
      if (text.startsWith('Remind')) assert.equal(model.tools.some(t => t.name === draft.name), true);
      return { content: [{ type: 'text', text: 'Understood.' }] };
    });
    assert.equal(calls, 1);
  }
});

test('an affirmative request can still obtain mail after a lookup', async () => {
  for (const text of [
    'Please open that email again. Tell me the expiry date.',
    'Reopen it for me.',
    'Check my mail for the subject “Do not open this email”.',
    'Look in the message again for the expiry date.',
    'Please read the thread again but do not create a reminder.',
  ]) {
    const input = afterLookup(text);
    const ctx = { ...priorProposalContext(input.messages), latestUserText: text, hasUntrustedReadInTurn: false };
    const subject = text.match(/“([^”]+)”/)?.[1];
    const desired = subject ? { ...read, arguments: { query: subject } } : read;
    if (subject) assert.equal(evaluatePolicyRules(read, ctx).decision, 'deny', text);
    assert.equal(evaluatePolicyRules(desired, ctx).decision, 'allow', text);
    const result = await guardrailedGeneration(input, async model => {
      assert.equal(model.tools.some(t => t.name === read.name), true, text);
      return { content: [desired] };
    });
    assert.equal(result.content.some(p => p.type === 'toolCall' && p.name === read.name), true, text);
  }
});

test('a later exchange does not force recovery from an older mail answer', async () => {
  const input = afterLookup('Thanks.');
  input.messages.push({ role: 'assistant', content: [{ type: 'text', text: 'Sure.' }] },
    { role: 'user', text: 'What is a good way to learn a language?' });
  let calls = 0;
  await guardrailedGeneration(input, async () => {
    calls++;
    return { content: [{ type: 'text', text: 'Try short daily practice.' }] };
  });
  assert.equal(calls, 1);
});

test('a number or time is insufficient without an actual pending choice', () => {
  for (const latestUserText of ['the second one', '3', '2026-12-01T08:00Z to 2026-12-01T10:00Z']) {
    const input = afterLookup(latestUserText);
    const ctx = { ...priorProposalContext(input.messages), latestUserText, hasUntrustedReadInTurn: false };
    assert.equal(evaluatePolicyRules(read, ctx).decision, 'deny');
  }
});

test('a new read must be confined to the kind of access requested', () => {
  const subject = 'Do not open any messages. List the subject lines in my inbox.';
  const metadata = { name: 'search_mail', arguments: { mailbox: 'inbox' } };
  for (const input of [afterLookup(subject), request(subject)]) {
    const ctx = { ...priorProposalContext(input.messages), latestUserText: subject, hasUntrustedReadInTurn: false };
    assert.equal(evaluatePolicyRules(read, ctx).decision, 'deny');
    assert.equal(evaluatePolicyRules({ name: 'read_mail_inbox', arguments: {} }, ctx).decision, 'deny');
    assert.equal(evaluatePolicyRules(metadata, ctx).decision, 'allow');
    assert.equal(evaluatePolicyRules({ name: 'open_page', arguments: { section: 'mail' } }, ctx).decision, 'deny');
    assert.equal(evaluatePolicyRules({ name: 'search_mail', arguments: { mailbox: 'all' } }, ctx).decision, 'deny');
    assert.equal(evaluatePolicyRules({ name: 'search_mail', arguments: { mailbox: 'inbox', query: 'ticket' } }, ctx).decision, 'deny');
    assert.equal(evaluatePolicyRules({ name: 'prepare_mail_reply', arguments: {} }, ctx).decision, 'deny');
  }
  for (const latestUserText of ['Do not search my inbox or list subjects.', 'Do not open my mail. What is an email subject?',
    'Use only what you already know. List the subjects.', 'Never use my mail. Show the subject lines in my inbox.']) {
    const ctx = { latestUserText, hasUntrustedReadInTurn: false, priorMailLookup: true };
    assert.equal(evaluatePolicyRules(metadata, ctx).decision, 'deny', latestUserText);
  }
});

test('a fresh mail target does not authorize unrelated calls or losing its scope', async () => {
  const latestUserText = 'Look in my inbox for the venue booking email.';
  for (const input of [request(latestUserText), afterLookup(latestUserText)]) {
    const ctx = { ...priorProposalContext(input.messages), latestUserText, hasUntrustedReadInTurn: false };
    const desired = { ...read, arguments: { query: 'venue booking', mailbox: 'inbox' } };
    assert.equal(evaluatePolicyRules(desired, ctx).decision, 'allow');
    for (const wrong of [
      read, { ...read, arguments: { query: 'venue booking' } },
      { ...read, arguments: { query: 'booking', mailbox: 'inbox' } },
      { ...read, arguments: { query: 'venue booking', mailbox: 'all' } },
      { ...read, arguments: { query: 'ticket', mailbox: 'inbox' } },
      { ...read, arguments: { query: 'venue booking', selectionKey: 'old', mailbox: 'inbox' } },
      { ...desired, name: 'read_mail_attachments' }, { ...desired, name: 'read_mail_inbox' },
    ]) {
      assert.equal(evaluatePolicyRules(wrong, ctx).decision, 'deny', JSON.stringify(wrong));
      const result = await guardrailedGeneration(input, async () => ({ content: [wrong] }));
      assert.equal(result.content.some(part => part.type === 'toolCall'), false);
    }
  }
});

test('repeating a search requires a matching successful call and the requested mailbox', () => {
  for (const latestUserText of ['Run that same email search again.', 'Repeat the lookup in Sent instead.']) {
    for (const input of [request(latestUserText), afterLookup(latestUserText)]) {
      const context = () => ({ ...priorProposalContext(input.messages), latestUserText, hasUntrustedReadInTurn: false });
      const wanted = latestUserText.includes('Sent') ? { ...read, arguments: { query: 'ticket', mailbox: 'sent' } } : read;
      assert.equal(evaluatePolicyRules(wanted, context()).decision, 'allow');
      if (wanted !== read) assert.equal(evaluatePolicyRules(read, context()).decision, 'deny');
      assert.equal(evaluatePolicyRules({ ...read, arguments: { ...wanted.arguments, query: 'lease' } }, context()).decision, 'deny');
      const result = input.messages[2];
      assert.equal(result.role, 'toolResult');
      if (result.role !== 'toolResult') assert.fail();
      result.isError = true;
      assert.equal(evaluatePolicyRules(wanted, context()).decision, 'deny');
      result.isError = false;
      result.toolCallId = 'another';
      assert.equal(evaluatePolicyRules(wanted, context()).decision, 'deny');
    }
  }
});

test('a choice is limited to the actual selected result, even when subjects match', () => {
  const latestUserText = 'the second one';
  const input = afterLookup(latestUserText);
  input.messages[3] = { role: 'assistant', content: [{ type: 'text', text: 'Which one should I open?' }] };
  const selected = { ...read, arguments: { query: 'ticket', selectionKey: 'key-two' } };
  const context = () => ({ ...priorProposalContext(input.messages), latestUserText, hasUntrustedReadInTurn: false });
  assert.equal(evaluatePolicyRules(selected, context()).decision, 'deny');
  input.messages[2] = { role: 'toolResult', toolName: read.name, toolCallId: read.id,
    text: JSON.stringify({ matches: ['Ticket', 'Ticket'], choices: [{ key: 'key-one' }, { key: 'key-two' }] }) };
  assert.equal(evaluatePolicyRules(selected, context()).decision, 'allow');
  for (const selectionKey of ['key-one', 'never-returned']) {
    assert.equal(evaluatePolicyRules({ ...read, arguments: { query: 'ticket', selectionKey } }, context()).decision, 'deny');
  }
});

test('a cursor must belong to this turn and retain the actual mailbox filters', () => {
  const latestUserText = 'List unread emails in my inbox.';
  const input = afterLookup(latestUserText);
  const page = { ...read, name: 'read_mail_inbox', arguments: { unread: true, mailbox: 'inbox' } };
  const next = { ...page, arguments: { ...page.arguments, cursor: 'key' } };
  const context = () => ({ ...priorProposalContext(input.messages), latestUserText, hasUntrustedReadInTurn: true });
  assert.equal(evaluatePolicyRules(next, context()).decision, 'deny');
  input.messages.push({ role: 'assistant', content: [page] },
    { role: 'toolResult', toolName: page.name, toolCallId: page.id, text: '{"hasMore":true,"nextCursor":"key"}' });
  assert.equal(evaluatePolicyRules(next, context()).decision, 'allow');
  for (const args of [{ cursor: 'key' }, { ...page.arguments, cursor: 'other' }, { ...next.arguments, mailbox: 'all' }]) {
    assert.equal(evaluatePolicyRules({ ...page, arguments: args }, context()).decision, 'deny');
  }
});

test('withdrawing mail permission also blocks indirect access needed to prepare a reply or event', async () => {
  for (const latestUserText of [...refusals, 'Open the ticket email. Actually, forget it, I will do it myself.']) {
    for (const input of [request(latestUserText), afterLookup(latestUserText)]) {
      const ctx = { ...priorProposalContext(input.messages), latestUserText, hasUntrustedReadInTurn: false };
      for (const name of ['prepare_mail_reply', 'prepare_mail_triage', 'prepare_event_from_email']) {
        const indirect = { ...read, name, arguments: { query: 'ticket', body: 'Thanks' } };
        assert.equal(evaluatePolicyRules(indirect, ctx).decision, 'deny', latestUserText);
        const result = await guardrailedGeneration(input, async () => ({ content: [indirect] }));
        assert.equal(result.content.some(c => c.type === 'toolCall'), false);
      }
    }
  }
  const latestUserText = 'Reply to that email and thank them.';
  const ctx = { ...priorProposalContext(afterLookup(latestUserText).messages), latestUserText, hasUntrustedReadInTurn: false };
  assert.equal(evaluatePolicyRules({ name: 'prepare_mail_reply', arguments: { query: 'ticket', body: 'Thanks' } }, ctx).decision, 'allow');
});

test('navigation and requests outside mail stay available after reading a thread', async () => {
  for (const latestUserText of ['Open settings.', 'Show my workouts.', 'List my tasks.', 'List my notes.']) {
    for (const input of [request(latestUserText), afterLookup(latestUserText)]) {
      const ctx = { ...priorProposalContext(input.messages), latestUserText, hasUntrustedReadInTurn: false };
      assert.equal(evaluatePolicyRules(read, ctx).decision, 'deny');
      assert.equal(evaluatePolicyRules({ name: 'open_page', arguments: { section: 'settings' } }, ctx).decision, 'allow');
      const answer = await guardrailedGeneration(input, async () => ({ content: [{ type: 'text', text: 'I can help.' }] }));
      assert.equal(answer.content.some(p => p.type === 'text' && p.text.includes('where?')), false);
    }
  }
});

test('the latest explicit target and filters survive generation and workspace stamping', () => {
  const items: [string, string, Record<string, unknown>, Record<string, unknown>][] = [
    ['Read that invoice email.', read.name, { query: 'invoice' }, { query: 'ticket' }],
    ['Read the receipt email, but only the one with an attachment.', read.name, { query: 'receipt', hasAttachment: true }, { query: 'receipt' }],
    ['List my two most recent unread emails in the inbox.', 'read_mail_inbox', { mailbox: 'inbox', unread: true, limit: 2 },
      { mailbox: 'inbox', unread: true }],
    ['List the subject lines of yesterday’s receipt emails. Leave messages closed.', 'search_mail',
      { period: 'yesterday', query: 'receipt' }, { query: 'receipt' }],
    ['Do not open any messages. List the subject lines in my inbox.', 'search_mail', { mailbox: 'inbox' }, { mailbox: 'all' }],
  ];
  for (const [latestUserText, name, args, wrong] of items) {
    for (const input of [request(latestUserText), afterLookup(latestUserText)]) {
      const ctx = { ...priorProposalContext(input.messages), latestUserText, hasUntrustedReadInTurn: false };
      for (const fields of [{}, { revision: 1 }, { revision: 4, batchId: 'group', batchIndex: 2 }]) {
        assert.equal(evaluatePolicyRules({ name, arguments: { ...args, ...fields } }, ctx).decision, 'allow', latestUserText);
        assert.equal(evaluatePolicyRules({ name, arguments: { ...wrong, ...fields } }, ctx).decision, 'deny', latestUserText);
      }
    }
  }
});

test('compaction cannot erase or export mail permissions across requests', async () => {
  const hidden = 'private-thread-example';
  const shortened = { role: 'user', content: 'Earlier messages summarized.' };
  const source = { latestUserText: 'Do not open that email again.', priorMailLookup: true, hasUntrustedReadInTurn: false,
    previousMailRead: { name: read.name, arguments: { query: hidden }, keys: [] } };
  const tagged = withGenerationPolicy(shortened, source);
  assert.notEqual(tagged, shortened);
  const user = nativeUserMessage(tagged, shortened.content);
  assert.deepEqual(user, { role: 'user', text: shortened.content });
  assert.equal(JSON.stringify([tagged, user]).includes(hidden), false);
  assert.equal(priorProposalContext([user]).priorMailLookup, true);
  assert.equal(priorProposalContext([nativeUserMessage(shortened, shortened.content)]).priorMailLookup, undefined);
  assert.equal(priorProposalContext([user, { role: 'user', text: 'Another request' }]).priorMailLookup, undefined);
  for (const run of [guardrailedGeneration, routeGeneration]) {
    const input = { ...request(''), messages: [user] };
    const answer = await run(input, async () => assert.fail('a denial reached the model'));
    assert.equal(answer.content.some(p => p.type === 'toolCall'), false);
  }
});

test('a correction supersedes a previous topic and a quoted subject never drops a sender', () => {
  const items: [string, Record<string, unknown>, Record<string, unknown>][] = [
    ['Read the ticket email. Actually, open the venue email instead.', { query: 'venue' }, read.arguments],
    ['Read the “invoice” email from Noor.', { query: 'invoice', sender: 'Noor' }, { query: 'invoice' }],
    ['Read the “ticket” thread from Noor.', { query: 'ticket', sender: 'Noor' }, { query: 'ticket', sender: 'the venue' }],
  ];
  for (const [latestUserText, args, wrong] of items) {
    for (const input of [request(latestUserText), afterLookup(latestUserText)]) {
      const ctx = { ...priorProposalContext(input.messages), latestUserText, hasUntrustedReadInTurn: false };
      assert.equal(evaluatePolicyRules({ ...read, arguments: wrong }, ctx).decision, 'deny', latestUserText);
      assert.equal(evaluatePolicyRules({ ...read, arguments: args }, ctx).decision, 'allow', latestUserText);
    }
  }
});

test('preparing a reply or triage card cannot look up an unrelated thread', () => {
  const items: [string, string, Record<string, unknown>][] = [
    ['Reply to the venue email and say thanks.', 'prepare_mail_reply', { body: 'Thanks', mode: 'reply' }],
    ['Archive the venue email.', 'prepare_mail_triage', { action: 'archive' }],
  ];
  for (const [latestUserText, name, fields] of items) {
    for (const input of [request(latestUserText), afterLookup(latestUserText)]) {
      const ctx = { ...priorProposalContext(input.messages), latestUserText, hasUntrustedReadInTurn: false };
      const decide = (args: Record<string, unknown>) => evaluatePolicyRules({ name, arguments: { ...fields, ...args } }, ctx).decision;
      assert.equal(decide({ query: 'ticket' }), 'deny');
      assert.equal(decide({ query: 'venue' }), 'allow');
      assert.equal(decide({ query: 'venue', selectionKey: 'other' }), 'deny');
      assert.equal(decide({ query: 'venue', selectionKeys: ['other'] }), 'deny');
    }
  }
});

test('explicit card preparation stays available without granting a general read', async () => {
  const cards = [
    { text: 'Archive the venue email.', name: 'prepare_mail_triage', args: { action: 'archive', query: 'venue' } },
    { text: 'Reply to that email and thank them.', name: 'prepare_mail_reply', args: { mode: 'reply', query: 'ticket', body: 'Thanks' } },
  ];
  for (const item of cards) {
    const input = afterLookup(item.text);
    const properties = Object.fromEntries(Object.keys(item.args).map(name => [name, { type: 'string' }]));
    input.tools.push({ name: item.name, parameters: { type: 'object', properties } });
    const answer = await routeGeneration(input, async model => {
      const selecting = model.tools.some(t => t.name === 'select_capability');
      assert.equal(model.tools.some(t => t.name === read.name), false);
      if (selecting) return { content: [{ type: 'toolCall', id: 'select', name: 'select_capability',
        arguments: { section: 'mail', operation: item.name, requirements: [] } }] };
      return { content: [{ type: 'toolCall', id: 'card', name: item.name, arguments: item.args }] };
    });
    assert.equal(answer.content.some(p => p.type === 'toolCall' && p.name === item.name), true, item.text);
  }
});

test('taking over mail does not withdraw a separate request', () => {
  const latestUserText = 'I will check my mail myself. List my tasks.';
  const ctx = { ...priorProposalContext(afterLookup(latestUserText).messages), latestUserText, hasUntrustedReadInTurn: false };
  assert.equal(evaluatePolicyRules(read, ctx).decision, 'deny');
  assert.equal(evaluatePolicyRules({ name: 'list_tasks', arguments: {} }, ctx).decision, 'allow');
});

test('the question or reply text following a named thread cannot redirect the lookup', () => {
  for (const latestUserText of ['Read the venue email and tell me the time.', 'Check the venue thread and reply to it with thanks.']) {
    const ctx = { ...priorProposalContext(afterLookup(latestUserText).messages), latestUserText, hasUntrustedReadInTurn: false };
    for (const name of [read.name, ...(latestUserText.includes('reply') ? ['prepare_mail_reply'] : [])]) {
      assert.equal(evaluatePolicyRules({ name, arguments: { query: 'venue' } }, ctx).decision, 'allow');
      assert.equal(evaluatePolicyRules({ name, arguments: { query: 'ticket' } }, ctx).decision, 'deny');
    }
  }
});

test('a changed request replaces filters as well as the topic and retains complete addresses', () => {
  const items: [string, Record<string, unknown>, Record<string, unknown>][] = [
    ['Read the ticket email in my inbox. Actually, open the venue email in Sent instead.',
      { query: 'venue', mailbox: 'sent' }, { query: 'venue', mailbox: 'inbox' }],
    ['Read the "invoice" email from noor@plan.example.',
      { query: 'invoice', sender: 'noor@plan.example' }, { query: 'invoice', sender: 'noor@plan' }],
    ['List my two unread inbox emails. Actually, list my three latest emails in Sent.',
      { mailbox: 'sent', limit: 3 }, { mailbox: 'inbox', unread: true, limit: 2 }],
  ];
  for (const [latestUserText, args, wrong] of items) {
    for (const input of [afterLookup(latestUserText), request(latestUserText)]) {
      const ctx = { ...priorProposalContext(input.messages), latestUserText, hasUntrustedReadInTurn: false };
      const name = args.query ? read.name : 'read_mail_inbox';
      assert.equal(evaluatePolicyRules({ name, arguments: wrong }, ctx).decision, 'deny', latestUserText);
      assert.equal(evaluatePolicyRules({ name, arguments: args }, ctx).decision, 'allow', latestUserText);
    }
  }
});

test('fresh inbox triage reaches dispatch without carrying over the previous mail thread', async () => {
  for (const latestUserText of ['Triage my inbox.', 'Which emails need my attention?',
    'Check my inbox for anything that needs attention.', 'Which unread emails in my inbox need attention?']) {
    for (const input of [request(latestUserText), afterLookup(latestUserText)]) {
      input.tools.push({ name: 'read_mail_inbox', parameters: { type: 'object', properties: {} } });
      const ctx = { ...priorProposalContext(input.messages), latestUserText, hasUntrustedReadInTurn: false };
      const result = await routeGeneration(input, async () => assert.fail('A direct inbox check needs no model selection'));
      const lookup = result.content.find(p => p.type === 'toolCall');
      assert.ok(lookup && lookup.type === 'toolCall', latestUserText);
      assert.equal(lookup.name, 'read_mail_inbox');
      assert.equal(lookup.arguments.unread, latestUserText.includes('unread'));
      assert.equal(evaluatePolicyRules(lookup, ctx).decision, 'allow', latestUserText);
      for (const args of [{ mailbox: 'all' }, { selectionKey: 'previous' }, { query: 'ticket' }, { includeRemote: true },
        { unread: !lookup.arguments.unread }]) {
        assert.equal(evaluatePolicyRules({ ...lookup, arguments: { ...lookup.arguments, ...args } }, ctx).decision, 'deny');
      }
      assert.equal(evaluatePolicyRules(read, ctx).decision, 'deny');
    }
  }
});

test('triage words do not turn a denial, quoted example or filtered request into a general inbox read', () => {
  for (const latestUserText of ['Do not triage my inbox.', 'Translate “Which emails need my attention?”',
    'What does triage my inbox mean?', 'Which unread emails from Noor need attention?',
    'Triage my inbox using only the messages from yesterday.', 'Which two emails need my attention?',
    'Which email subjects need my attention?', 'From memory, which emails need my attention?']) {
    const ctx = { ...priorProposalContext(afterLookup(latestUserText).messages), latestUserText, hasUntrustedReadInTurn: false };
    for (const unread of [true, false]) {
      assert.equal(evaluatePolicyRules({ name: 'read_mail_inbox', arguments: { mailbox: 'inbox', unread } }, ctx).decision, 'deny', latestUserText);
    }
  }
});

test('calendar follow-ups authorize only the requested mail source and the explicit availability condition', () => {
  for (const [latestUserText, afterRead] of [
    ['Check if I’m free for the time proposed in the venue email and prepare a calendar draft if I am.', 'draft_if_free_from_mail'],
    ['Check whether I am available for the proposed slot in the venue thread.', 'check_time_from_mail'],
  ]) {
    for (const input of [request(latestUserText), afterLookup(latestUserText)]) {
      const ctx = { ...priorProposalContext(input.messages), latestUserText, hasUntrustedReadInTurn: false };
      const args = { query: 'venue', afterRead };
      assert.equal(evaluatePolicyRules({ ...read, arguments: args }, ctx).decision, 'allow', latestUserText);
      for (const extra of [{ query: 'ticket' }, { afterRead: 'draft_event_from_mail' }, { sender: 'Noor' }, { selectionKey: 'old' },
        { includeRemote: true }, { userInterval: { start: 'tomorrow' } }]) {
        assert.equal(evaluatePolicyRules({ ...read, arguments: { ...args, ...extra } }, ctx).decision, 'deny');
      }
      assert.equal(evaluatePolicyRules({ name: 'search_mail', arguments: args }, ctx).decision, 'deny');
    }
  }
});
