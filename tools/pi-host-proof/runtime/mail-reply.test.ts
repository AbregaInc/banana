import assert from 'node:assert/strict';
import { existsSync, mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, resolve } from 'node:path';
import test from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { build, type Plugin } from 'esbuild';
import type { MailNativeFn, MailOutcome, MailPickerQuestion } from './mail-reply.ts';
import type { MailEmailContext, MailReplyRequest } from './mail-entry.ts';
import type { NativeGenerateFn, NativeModelRequest, NativeModelResult, NativeToolCallPart, NativeToolDefinition } from './types.ts';

interface LoadedMailRuntime {
  runMailReply: (
    request: MailReplyRequest,
    options?: { native?: MailNativeFn; generate?: NativeGenerateFn; timeLimit?: number },
  ) => Promise<Record<string, any>>;
  mailProvider: (
    request: Partial<MailReplyRequest>,
    generate?: NativeGenerateFn,
  ) => { model: any; provider: any };
  mailResult: (outcome: MailOutcome) => Record<string, any>;
}

const directory = dirname(fileURLToPath(import.meta.url));
const upstream = resolve(process.env.PI_UPSTREAM ?? resolve(directory, '../../../../pi-upstream'));
const available = existsSync(resolve(upstream, 'packages/durable/src/index.ts'));
let runtime: LoadedMailRuntime | undefined;
async function load(): Promise<LoadedMailRuntime> {
  if (runtime) return runtime;
  const packages: Record<string, string> = { 'pi-ai': 'ai', 'pi-telemetry': 'telemetry', 'pi-durable': 'durable', 'pi-schema': 'schema', 'pi-codemode': 'codemode', chord: 'chord' };
  const plugin: Plugin = {
    name: 'upstream-source',
    setup(b) {
      b.onResolve({ filter: /^@earendil-works\/(pi-ai|pi-telemetry|pi-durable|pi-schema|pi-codemode|chord)(\/.*)?$/ }, ({ path }) => {
        const match = path.match(/^@earendil-works\/(pi-ai|pi-telemetry|pi-durable|pi-schema|pi-codemode|chord)(\/.*)?$/);
        const [, name, suffix] = match!;
        const base = resolve(upstream, 'packages', packages[name], 'src', suffix ? suffix.slice(1) : 'index');
        return { path: existsSync(base + '.ts') ? base + '.ts' : resolve(base, 'index.ts') };
      });
      b.onResolve({ filter: /^typebox$/ }, () => ({ path: resolve(upstream, 'node_modules/typebox/build/index.mjs') }));
    },
  };
  const outfile = resolve(mkdtempSync(resolve(tmpdir(), 'pi-mail-')), 'mail.mjs');
  await build({
    entryPoints: [resolve(directory, 'mail-entry.ts')],
    outfile,
    bundle: true,
    platform: 'node',
    format: 'esm',
    conditions: ['source'],
    plugins: [plugin],
    nodePaths: [resolve(upstream, 'node_modules')],
    logLevel: 'silent',
    banner: { js: "import { createRequire } from 'module'; const require = createRequire(import.meta.url);" },
  });
  runtime = (await import(pathToFileURL(outfile).href)) as LoadedMailRuntime;
  return runtime;
}

const email: MailEmailContext = {
  subject: 'Room',
  from: 'colleague@plan.example',
  account: 'noor@plan.example',
  to: 'colleague@plan.example',
  cc: '',
  email: 'Can you confirm the room is Oak?',
};
const call = (name: string, args: Record<string, any>, id: string): NativeModelResult => ({
  content: [{ type: 'toolCall', id, name, arguments: args }],
});

type ScriptedStep = NativeModelResult | ((request: NativeModelRequest, index: number) => NativeModelResult | Promise<NativeModelResult>);

function scripted(steps: ScriptedStep[]) {
  const requests: NativeModelRequest[] = [];
  let index = 0;
  const generate: NativeGenerateFn = async (request) => {
    requests.push(request);
    const step = steps[Math.min(index++, steps.length - 1)];
    return typeof step === 'function' ? step(request, index) : step;
  };
  return { generate, requests };
}
function natives(handlers: Record<string, (args: Record<string, any>) => Record<string, any>> = {}) {
  const calls: Array<{ name: string; args: Record<string, any> }> = [];
  const native: MailNativeFn = async (name, args) => {
    calls.push({ name, args });
    if (handlers[name]) return handlers[name](args);
    if (name === 'check_reply') return { ok: true };
    if (name === 'check_picker') return { ok: true, picker: { reply: 'needed', questions: args.questions as MailPickerQuestion[] } };
    return { records: [{ kind: 'selectedMessage', from: 'owner', subject: 'Room', text: 'Earlier note.' }] };
  };
  return { native, calls };
}

test('a checked reply becomes the body; required tool choice and reasoning budget reach the native model', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const model = scripted([call('read_thread', {}, 'r1'), call('submit_reply', { body: ' Yes, it is Oak. ' }, 's1')]);
  const tools = natives();
  const result = await runMailReply(
    { task: 'Write my reply.', email, provider: 'mac-local', modelId: 'test-model', thinking: 'low', reasoningBudget: 1024 },
    { native: tools.native, generate: model.generate },
  );
  assert.deepEqual(result, { body: 'Yes, it is Oak.' });
  assert.deepEqual(tools.calls.map((c) => c.name), ['read_thread', 'check_reply']);
  for (const request of model.requests) {
    assert.equal(request.toolChoice, 'required');
    assert.equal(request.reasoningBudget, 1024);
    assert.equal(request.backend, 'mac-local');
    assert.equal(request.reasoning, 'low');
  }
  assert.deepEqual(
    model.requests[0].tools.map((t: NativeToolDefinition) => t.name).sort(),
    ['ask_owner', 'check_time', 'find_free_time', 'list_calendar_events', 'no_reply_needed', 'read_attachments', 'read_thread', 'search_mail', 'submit_reply'],
  );
});

test('Apple requests carry no reasoning or backend', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const model = scripted([call('submit_reply', { body: 'Yes.' }, 's1')]);
  const result = await runMailReply({ email }, { native: natives().native, generate: model.generate });
  assert.deepEqual(result, { body: 'Yes.' });
  assert.equal(model.requests[0].backend, undefined);
  assert.equal(model.requests[0].reasoning, undefined);
  assert.equal(model.requests[0].toolChoice, 'required');
});

test('a rejected reply returns the problem to the model, which may then ask the owner', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const model = scripted([
    call('submit_reply', { body: 'It costs $40.' }, 's1'),
    (request) => {
      const last = request.messages.at(-1)!;
      assert.equal(last.role, 'toolResult');
      assert.match((last as { text: string }).text, /"accepted":false/);
      return call('ask_owner', { questions: [{ question: 'Is the room Oak?', control: 'yes_no', options: [], quote: 'Can you confirm the room is Oak?' }] }, 'a1');
    },
  ]);
  const tools = natives({ check_reply: () => ({ ok: false, problem: 'Unsupported amount.' }) });
  const result = await runMailReply({ email }, { native: tools.native, generate: model.generate });
  assert.equal(result.reply, 'needed');
  assert.deepEqual((result.questions as MailPickerQuestion[]).map((q) => q.control), ['yes_no']);
});

test('no_reply_needed maps to noReply with the reason', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const model = scripted([call('no_reply_needed', { reason: 'A shipping notice.' }, 'n1')]);
  assert.deepEqual(await runMailReply({ email }, { native: natives().native, generate: model.generate }), { noReply: true, reason: 'A shipping notice.' });
});

test('a picker with no grounded question is refused and the model must try again', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const model = scripted([
    call('ask_owner', { questions: [{ question: 'What?', control: 'text', options: [], quote: 'not in mail' }] }, 'a1'),
    call('submit_reply', { body: 'Yes.' }, 's1'),
  ]);
  const tools = natives({ check_picker: () => ({ ok: true, picker: { reply: 'needed', questions: [] } }) });
  assert.deepEqual(await runMailReply({ email }, { native: tools.native, generate: model.generate }), { body: 'Yes.' });
});

test('reads past the budget tell the model to finish without calling Banana', { skip: !available }, async () => {
  const { runMailReply } = await load();
  let reads = 0;
  const model = scripted([() => (reads++ < 8 ? call('search_mail', { query: 'oak room' }, 'q' + reads) : call('submit_reply', { body: 'Yes.' }, 's1'))]);
  const tools = natives();
  const result = await runMailReply({ email }, { native: tools.native, generate: model.generate });
  assert.deepEqual(result, { body: 'Yes.' });
  assert.equal(tools.calls.filter((c) => c.name === 'search_mail').length, 6);
  assert.match((model.requests[7].messages.at(-1) as { text: string }).text, /Limit reached/);
});

test('rejected checks past the budget stop reaching Banana', { skip: !available }, async () => {
  const { runMailReply } = await load();
  let tries = 0;
  const model = scripted([() => (tries++ < 5 ? call('submit_reply', { body: 'It costs $40.' }, 's' + tries) : call('no_reply_needed', { reason: 'Gave up.' }, 'n1'))]);
  const tools = natives({ check_reply: () => ({ ok: false, problem: 'Unsupported amount.' }) });
  const result = await runMailReply({ email }, { native: tools.native, generate: model.generate });
  assert.equal(tools.calls.filter((c) => c.name === 'check_reply').length, 4);
  assert.deepEqual(result, { noReply: true, reason: 'Gave up.' });
});

test('a model that stops without a finishing tool is nudged once, then the run ends without an outcome', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const model = scripted([{ content: [{ type: 'text', text: 'Sure, here is a reply.' }] }]);
  const result = await runMailReply({ email }, { native: natives().native, generate: model.generate });
  assert.equal(model.requests.length, 2, 'one continuation, not a loop');
  assert.match(model.requests[1].messages.map((m) => ('text' in m ? m.text : '')).join('\n'), /You have not finished/);
  assert.ok(result.error);
});

test('a nudged model can still finish', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const model = scripted([{ content: [{ type: 'text', text: 'Thinking.' }] }, call('submit_reply', { body: 'Yes.' }, 's1')]);
  assert.deepEqual(await runMailReply({ email }, { native: natives().native, generate: model.generate }), { body: 'Yes.' });
});

test('a proposed time is checked on the calendar before the reply; day words go to native code unchanged', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const model = scripted([
    call('check_time', { day: 'Tuesday', start: '15:00', durationMinutes: 45 }, 'c1'),
    (request) => {
      assert.match((request.messages.at(-1) as { text: string }).text, /"available":false/);
      return call('find_free_time', { date: 'Tuesday', durationMinutes: 45 }, 'f1');
    },
    call('submit_reply', { body: 'Tuesday at 3 does not work for me; could we do 16:00?' }, 's1'),
  ]);
  const tools = natives({
    check_time: () => ({ available: false, answer: 'You have a conflict.' }),
    find_free_time: () => ({ windows: [{ date: '2026-11-24', start: '16:00', end: '17:00' }] }),
  });
  const result = await runMailReply({ email }, { native: tools.native, generate: model.generate });
  assert.equal(result.body, 'Tuesday at 3 does not work for me; could we do 16:00?');
  assert.deepEqual(tools.calls.map((c) => c.name), ['check_time', 'find_free_time', 'check_reply']);
  assert.deepEqual(tools.calls[0].args, { day: 'Tuesday', start: '15:00', durationMinutes: 45 });
});

test('calendar reads have their own budget', { skip: !available }, async () => {
  const { runMailReply } = await load();
  let n = 0;
  const model = scripted([() => (n++ < 6 ? call('find_free_time', { date: 'today' }, 'f' + n) : call('submit_reply', { body: 'Yes.' }, 's1'))]);
  const tools = natives({ find_free_time: () => ({ windows: [] }) });
  await runMailReply({ email }, { native: tools.native, generate: model.generate });
  assert.equal(tools.calls.filter((c) => c.name === 'find_free_time').length, 4);
});

test('interactive requests run without thinking even when a level is requested', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const model = scripted([call('submit_reply', { body: 'Yes.' }, 's1')]);
  await runMailReply({ email, provider: 'mac-local', modelId: 'm', thinking: 'low', interactive: true }, { native: natives().native, generate: model.generate });
  assert.equal(model.requests[0].reasoning, 'off');
});

test('outcome mapping', { skip: !available }, async () => {
  const { mailResult } = await load();
  assert.deepEqual(mailResult({}), { error: 'The model finished without a reply.' });
  assert.deepEqual(mailResult({ clarification: 'Which day?' }), { note: 'Which day?' });
});

test('ask_owner accepts omitted options and normalizes them to [] before check_picker', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const model = scripted([
    call('ask_owner', { questions: [{ question: 'Are you available?', control: 'yes_no', quote: 'Can you confirm the room is Oak?' }] }, 'a1'),
  ]);
  const tools = natives();
  const result = await runMailReply({ email }, { native: tools.native, generate: model.generate });
  assert.equal(result.reply, 'needed');
  assert.deepEqual((tools.calls[0].args.questions as MailPickerQuestion[])[0].options, []);
});

test('mode new uses compose instructions, omits reply-only tools, adopts sanitized check.body, and forwards temperature 0.4', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const model = scripted([call('submit_reply', { body: 'Hi team, let us meet tomorrow.\n\nBest,\nNoor' }, 's1')]);
  const tools = natives({
    check_reply: () => ({ ok: true, body: 'Hi team, let us meet tomorrow.' }),
  });
  const result = await runMailReply(
    {
      task: 'Write an invite to the team.',
      email: { subject: 'Sync', from: '', account: 'noor@plan.example', to: 'team@plan.example', cc: '', mode: 'new', email: '' },
      provider: 'mac-local',
      modelId: 'test-model',
      temperature: 0.4,
    },
    { native: tools.native, generate: model.generate },
  );
  assert.deepEqual(result, { body: 'Hi team, let us meet tomorrow.' });
  assert.equal(model.requests[0].temperature, 0.4);
  assert.match(model.requests[0].instructions, /writing a new email/);
  assert.deepEqual(model.requests[0].tools.map((t: NativeToolDefinition) => t.name).sort(), ['ask_owner', 'check_time', 'find_free_time', 'list_calendar_events', 'search_mail', 'submit_reply']);
});

test('repeated submit_reply past check limit terminates instead of spinning', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const model = scripted([call('submit_reply', { body: 'It costs $40.' }, 's1')]);
  const tools = natives({ check_reply: () => ({ ok: false, problem: 'Unsupported amount.' }) });
  const result = await runMailReply({ email }, { native: tools.native, generate: model.generate });
  assert.equal(tools.calls.filter((c) => c.name === 'check_reply').length, 4);
  assert.equal(model.requests.length, 6);
  assert.ok(result.error);
});

test('non-picker mail mode omits no_reply_needed mentions while picker mode uses picker instructions', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const nonPicker = scripted([call('submit_reply', { body: 'Yes.' }, 's1')]);
  await runMailReply({ email, picker: false, task: 'Write my reply.' }, { native: natives().native, generate: nonPicker.generate });
  assert.doesNotMatch(nonPicker.requests[0].instructions, /no_reply_needed/);
  assert.match(nonPicker.requests[0].instructions, /use them directly without blocking on the calendar/);
  assert.ok(!nonPicker.requests[0].tools.some((t: NativeToolDefinition) => t.name === 'no_reply_needed'));

  const pickerModel = scripted([call('no_reply_needed', { reason: 'Notice only.' }, 'n1')]);
  await runMailReply({ email, picker: true }, { native: natives().native, generate: pickerModel.generate });
  assert.match(pickerModel.requests[0].instructions, /quick controls/);
  assert.doesNotMatch(pickerModel.requests[0].instructions, /merely for reassurance/);
  assert.ok(pickerModel.requests[0].tools.some((t: NativeToolDefinition) => t.name === 'no_reply_needed'));
});

test('picker submit_reply failure hints ask_owner and repeated ask_owner failure terminates boundedly', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const rejectReply = scripted([
    call('submit_reply', { body: 'Approved your refund.' }, 's1'),
    call('no_reply_needed', { reason: 'Done.' }, 'n1'),
  ]);
  const replyTools = natives({ check_reply: () => ({ ok: false, problem: 'Only owner can confirm.' }) });
  await runMailReply({ email, picker: true }, { native: replyTools.native, generate: rejectReply.generate });
  const hintMsg = (rejectReply.requests[1].messages.at(-1) as { text: string }).text;
  assert.match(hintMsg, /call ask_owner instead/);

  const badPicker = scripted([call('ask_owner', { questions: [{ question: 'Too long', control: 'text', quote: 'Can you confirm the room is Oak?' }] }, 'a1')]);
  const pickerTools = natives({ check_picker: () => ({ ok: false, problem: 'Keep each question concise (3-140 characters, under 12 words).' }) });
  const res = await runMailReply({ email, picker: true }, { native: pickerTools.native, generate: badPicker.generate });
  assert.equal(pickerTools.calls.filter((c) => c.name === 'check_picker').length, 4);
  assert.equal(badPicker.requests.length, 6);
  assert.match((badPicker.requests[1].messages.at(-1) as { text: string }).text, /140 characters/);
  assert.ok(res.error);
});

test('provider error messages preserve Error.message without a leading Error prefix', { skip: !available }, async () => {
  const { mailProvider } = await load();
  const { model, provider } = mailProvider(
    { provider: 'mac-local', modelId: 'test-model' },
    async () => {
      throw new Error('The local model returned an empty response.');
    },
  );
  const events = provider.streamSimple(model, {
    messages: [{ role: 'user', content: 'Hi', timestamp: 1 }],
    tools: [{ name: 'submit_reply', description: 'Submit', parameters: { type: 'object', properties: {} } }],
  });
  const result = (await events.result()) as { stopReason: string; errorMessage: string };
  assert.equal(result.stopReason, 'error');
  assert.equal(result.errorMessage, 'The local model returned an empty response.');
});

test('default native bridge sends { name, arguments } packets matching MailPiReply.handle', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const originalStart = globalThis.nativeToolStart;
  const originalCancel = globalThis.nativeToolCancel;
  const sent: Array<Record<string, unknown>> = [];
  let seq = 0;
  globalThis.nativeToolStart = (raw, complete) => {
    const packet = JSON.parse(raw) as Record<string, unknown>;
    sent.push(packet);
    queueMicrotask(() => {
      const value = packet.name === 'check_reply'
        ? { ok: true }
        : { records: [{ kind: 'selectedMessage', from: 'owner', subject: 'Room', text: 'Confirmed Oak.' }] };
      complete(JSON.stringify({ ok: true, value }));
    });
    return ++seq;
  };
  globalThis.nativeToolCancel = () => {};
  try {
    const model = scripted([call('read_thread', {}, 'r1'), call('submit_reply', { body: 'Yes, Oak.' }, 's1')]);
    const result = await runMailReply({ email }, { generate: model.generate });
    assert.deepEqual(result, { body: 'Yes, Oak.' });
    assert.deepEqual(sent, [
      { name: 'read_thread', arguments: {} },
      { name: 'check_reply', arguments: { body: 'Yes, Oak.' } },
    ]);
  } finally {
    globalThis.nativeToolStart = originalStart;
    globalThis.nativeToolCancel = originalCancel;
  }
});

test('mail composer exposes list_calendar_events inside the calendar read budget', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const model = scripted([
    call('list_calendar_events', { startDate: '2026-12-03', endDate: '2026-12-10', query: 'PT', calendar: 'Health' }, 'l1'),
    (request) => {
      assert.match((request.messages.at(-1) as { text: string }).text, /"items"/);
      return call('submit_reply', { body: 'Your PT sessions on Dec 3 and Dec 10 are still on.' }, 's1');
    },
  ]);
  const tools = natives({
    list_calendar_events: () => ({ totalCount: 2, items: [{ title: 'PT', date: '2026-12-03' }, { title: 'PT', date: '2026-12-10' }] }),
  });
  const result = await runMailReply({ email }, { native: tools.native, generate: model.generate });
  assert.equal(result.body, 'Your PT sessions on Dec 3 and Dec 10 are still on.');
  assert.deepEqual(tools.calls.map((c) => c.name), ['list_calendar_events', 'check_reply']);
  assert.deepEqual(tools.calls[0].args, { startDate: '2026-12-03', endDate: '2026-12-10', query: 'PT', calendar: 'Health' });
});

test('submit_reply requires explicit date and clock time when confirming an available slot checked by check_time', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const model = scripted([
    call('check_time', { day: '2026-12-05', start: '10:00', end: '11:00' }, 'c1'),
    call('submit_reply', { body: 'That works, thank you.' }, 's1'),
    (request) => {
      const last = request.messages.at(-1) as { text: string };
      assert.match(last.text, /"accepted":false/);
      assert.match(last.text, /include the confirmed date and clock time/);
      return call('submit_reply', { body: 'Saturday, Dec 5 at 10:00 AM works for me, thank you.' }, 's2');
    },
  ]);
  const tools = natives({
    check_time: () => ({ available: true, answer: "You're free on Dec 5, 2026 from 10:00 AM to 11:00 AM." }),
  });
  const result = await runMailReply({ email }, { native: tools.native, generate: model.generate });
  assert.equal(result.body, 'Saturday, Dec 5 at 10:00 AM works for me, thank you.');
  assert.deepEqual(tools.calls.map((c) => c.name), ['check_time', 'check_reply']);
});

test('repeat find_free_time after non-empty windows returns cached windows and removes exhausted tools from subsequent requests', { skip: !available }, async () => {
  const { runMailReply } = await load();
  let thirdTurnMessage = '';
  let postRepeatTools: string[] = [];
  let postBudgetTools: string[] = [];
  const model = scripted([
    call('check_time', { day: '2026-12-03', start: '15:45' }, 'c1'),
    call('find_free_time', { date: '2026-12-03', durationMinutes: 60 }, 'f1'),
    call('find_free_time', { date: '2026-12-03', after: '16:45', durationMinutes: 60 }, 'f2'),
    (request) => {
      thirdTurnMessage = (request.messages.at(-1) as { text: string }).text;
      postRepeatTools = request.tools.map((t) => t.name);
      return call('list_calendar_events', { startDate: '2026-12-03', endDate: '2026-12-03' }, 'l1');
    },
    call('check_time', { day: '2026-12-03', start: '11:00' }, 'c2'),
    call('list_calendar_events', { startDate: '2026-12-03', endDate: '2026-12-04' }, 'l2'),
    (request) => {
      postBudgetTools = request.tools.map((t) => t.name);
      return call('submit_reply', { body: 'I have PT at 3:45 PM on Dec 3, but 10:00 AM–11:00 AM works for me.' }, 's1');
    },
  ]);
  const tools = natives({
    check_time: () => ({ available: false, answer: 'You have PT with Kyle at 15:45 on 2026-12-03.' }),
    find_free_time: () => ({ date: '2026-12-03', windows: [{ date: '2026-12-03', start: '09:00', end: '15:45' }] }),
    list_calendar_events: () => ({ totalCount: 1, items: [] }),
  });
  const result = await runMailReply({ email }, { native: tools.native, generate: model.generate });
  assert.equal(result.body, 'I have PT at 3:45 PM on Dec 3, but 10:00 AM–11:00 AM works for me.');
  assert.match(thirdTurnMessage, /"alreadyFetched":true/);
  assert.match(thirdTurnMessage, /Do not call find_free_time again/);
  assert.equal(postRepeatTools.includes('find_free_time'), false);
  assert.equal(postRepeatTools.includes('check_time'), true);
  assert.equal(postBudgetTools.includes('check_time'), false);
  assert.equal(postBudgetTools.includes('find_free_time'), false);
  assert.equal(postBudgetTools.includes('list_calendar_events'), false);
  assert.equal(postBudgetTools.includes('submit_reply'), true);
  assert.deepEqual(tools.calls.map((c) => c.name), ['check_time', 'find_free_time', 'list_calendar_events', 'check_reply']);
});

test('finishNudge strips non-terminal research tools after reads or calendar checks so follow-up finishes with a terminal tool', { skip: !available }, async () => {
  const { runMailReply } = await load();
  let nudgeTools: string[] = [];
  const model = scripted([
    call('check_time', { day: '2026-12-03', start: '15:45' }, 'c1'),
    { content: [{ type: 'text', text: 'I am busy then, sorry!' }] },
    (request) => {
      nudgeTools = request.tools.map((t) => t.name);
      return call('submit_reply', { body: 'I have a conflict on 2026-12-03 at 3:45 PM.' }, 's1');
    },
  ]);
  const tools = natives({
    check_time: () => ({ available: false, answer: 'Busy at 15:45 on 2026-12-03.' }),
  });
  const result = await runMailReply({ email }, { native: tools.native, generate: model.generate });
  assert.equal(result.body, 'I have a conflict on 2026-12-03 at 3:45 PM.');
  assert.deepEqual(nudgeTools.sort(), ['ask_owner', 'no_reply_needed', 'submit_reply']);
});

test('find_free_time strips conflicting period when date is present before calling native', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const model = scripted([
    call('find_free_time', { date: '2026-12-04', period: 'thisWeek', durationMinutes: 45 }, 'f1'),
    call('submit_reply', { body: 'I am free on 2026-12-04 between 13:00 and 16:00.' }, 's1'),
  ]);
  const tools = natives({
    find_free_time: () => ({ date: '2026-12-04', windows: [{ date: '2026-12-04', start: '13:00', end: '16:00' }] }),
  });
  const result = await runMailReply({ email }, { native: tools.native, generate: model.generate });
  assert.equal(result.body, 'I am free on 2026-12-04 between 13:00 and 16:00.');
  const freeCall = tools.calls.find((c) => c.name === 'find_free_time');
  assert.deepEqual(freeCall?.args, { date: '2026-12-04', durationMinutes: 45 });
});

test('successful read_thread and read_attachments exhaust those zero-arg tools from later turns while keeping search_mail', { skip: !available }, async () => {
  const { runMailReply } = await load();
  let afterThreadTools: string[] = [];
  let afterAttachmentsTools: string[] = [];
  const model = scripted([
    call('read_thread', {}, 'r1'),
    (request) => {
      afterThreadTools = request.tools.map((t) => t.name);
      return call('read_attachments', {}, 'r2');
    },
    (request) => {
      afterAttachmentsTools = request.tools.map((t) => t.name);
      return call('submit_reply', { body: 'Confirmed Oak.' }, 's1');
    },
  ]);
  const result = await runMailReply({ email }, { native: natives().native, generate: model.generate });
  assert.equal(result.body, 'Confirmed Oak.');
  assert.equal(afterThreadTools.includes('read_thread'), false);
  assert.equal(afterThreadTools.includes('read_attachments'), true);
  assert.equal(afterThreadTools.includes('search_mail'), true);
  assert.equal(afterAttachmentsTools.includes('read_attachments'), false);
  assert.equal(afterAttachmentsTools.includes('search_mail'), true);
});

test('bare picker tasks use decision-first prompt while non-picker and custom tasks keep original task text', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const emptyPicker = scripted([call('no_reply_needed', { reason: 'Done.' }, 'n1')]);
  await runMailReply({ email, picker: true }, { native: natives().native, generate: emptyPicker.generate });
  assert.match((emptyPicker.requests[0].messages[0] as { text: string }).text, /^Decide how to handle this email:/);

  const bareReplyPicker = scripted([call('no_reply_needed', { reason: 'Done.' }, 'n2')]);
  await runMailReply({ email, picker: true, task: 'Write my reply.' }, { native: natives().native, generate: bareReplyPicker.generate });
  assert.match((bareReplyPicker.requests[0].messages[0] as { text: string }).text, /^Decide how to handle this email:/);

  const voicePicker = scripted([call('ask_owner', { questions: [{ control: 'text', question: 'Confirm scope?', quote: 'Can you confirm?' }] }, 'n3')]);
  await runMailReply(
    { email, picker: true, task: 'Write my reply.\n\nOwner voice (direct): Keep replies concise.' },
    { native: natives().native, generate: voicePicker.generate },
  );
  const voicePickerPrompt = (voicePicker.requests[0].messages[0] as { text: string }).text;
  assert.match(voicePickerPrompt, /^Decide how to handle this email:/);
  assert.match(voicePickerPrompt, /Owner voice \(direct\): Keep replies concise\./);

  const genericPicker = scripted([call('no_reply_needed', { reason: 'Done.' }, 'n4')]);
  await runMailReply(
    { email, picker: true, task: 'Draft a reply to the selected message.\n\nOwner voice (general owner style): Be direct.' },
    { native: natives().native, generate: genericPicker.generate },
  );
  assert.match((genericPicker.requests[0].messages[0] as { text: string }).text, /^Decide how to handle this email:[\s\S]*Owner voice \(general owner style\)/);

  const nonPicker = scripted([call('submit_reply', { body: 'Yes.' }, 's1')]);
  await runMailReply({ email, picker: false }, { native: natives().native, generate: nonPicker.generate });
  assert.match((nonPicker.requests[0].messages[0] as { text: string }).text, /^Write my reply\./);
});

test('exhausting submit_reply removes submit_reply and lookup tools from subsequent turns and keeps ask_owner available in picker and interactive modes', { skip: !available }, async () => {
  const { runMailReply } = await load();
  let pickerTries = 0;
  let pickerPostLimitTools: string[] = [];
  const pickerModel = scripted([
    (request) => {
      if (pickerTries++ < 5) return call('submit_reply', { body: 'It costs $40.' }, 'p' + pickerTries);
      pickerPostLimitTools = request.tools.map((t) => t.name);
      return call(
        'ask_owner',
        { questions: [{ control: 'yes_no', question: 'Confirm room Oak?', quote: 'Can you confirm the room is Oak?' }] },
        'pa1',
      );
    },
  ]);
  const pickerTools = natives({ check_reply: () => ({ ok: false, problem: 'Unsupported amount.' }) });
  const pickerResult = await runMailReply({ email, picker: true }, { native: pickerTools.native, generate: pickerModel.generate });
  assert.equal(pickerPostLimitTools.includes('submit_reply'), false);
  assert.equal(pickerPostLimitTools.includes('check_time'), false);
  assert.equal(pickerPostLimitTools.includes('search_mail'), false);
  assert.equal(pickerPostLimitTools.includes('ask_owner'), true);
  assert.equal(pickerPostLimitTools.includes('no_reply_needed'), true);
  assert.equal(pickerResult.reply, 'needed');
  assert.equal(pickerResult.questions?.length, 1);

  let interactiveTries = 0;
  let interactivePostLimitTools: string[] = [];
  const interactiveModel = scripted([
    (request) => {
      if (interactiveTries++ < 5) return call('submit_reply', { body: 'It costs $40.' }, 'i' + interactiveTries);
      interactivePostLimitTools = request.tools.map((t) => t.name);
      return call('ask_owner', { note: 'Please confirm the amount.' }, 'ia1');
    },
  ]);
  const interactiveTools = natives({ check_reply: () => ({ ok: false, problem: 'Unsupported amount.' }) });
  const interactiveResult = await runMailReply(
    { email, picker: false },
    { native: interactiveTools.native, generate: interactiveModel.generate },
  );
  assert.equal(interactivePostLimitTools.includes('submit_reply'), false);
  assert.equal(interactivePostLimitTools.includes('check_time'), false);
  assert.equal(interactivePostLimitTools.includes('ask_owner'), true);
  assert.equal(interactiveResult.note, 'Please confirm the amount.');
});

test('submit_reply rejects confirming a conflicted slot from check_time while allowing declining and proposing an open window', { skip: !available }, async () => {
  const { runMailReply } = await load();
  let secondRequestLastMsg = '';
  const model = scripted([
    call('check_time', { day: 'tuesday', start: '13:30' }, 'c1'),
    call('submit_reply', { body: 'I can do Tuesday at 1:30pm.' }, 's1'),
    (request) => {
      secondRequestLastMsg = (request.messages.at(-1) as { text: string }).text;
      return call(
        'submit_reply',
        { body: "Sorry, I have a conflict at 1:30 PM on Tuesday, so that won't work. Could we do 3:00 PM–4:00 PM instead?" },
        's2',
      );
    },
  ]);
  const tools = natives({
    check_time: () => ({
      available: false,
      conflicts: [{ title: 'Existing Meeting', start: 'requested', end: 'requested' }],
      windows: [{ start: '15:00', end: '16:00' }],
    }),
  });
  const result = await runMailReply({ email }, { native: tools.native, generate: model.generate });
  assert.match(secondRequestLastMsg, /"accepted":false/);
  assert.match(secondRequestLastMsg, /Calendar check reported a conflict/);
  assert.equal(
    result.body,
    "Sorry, I have a conflict at 1:30 PM on Tuesday, so that won't work. Could we do 3:00 PM–4:00 PM instead?",
  );
  assert.deepEqual(tools.calls.map((c) => c.name), ['check_time', 'check_reply']);

  const vagueModel = scripted([
    call('check_time', { day: 'tuesday', start: '13:30' }, 'c2'),
    call('submit_reply', { body: 'Yes, Tuesday works!' }, 's3'),
    (request) => {
      const msg = (request.messages.at(-1) as { text: string }).text;
      assert.match(msg, /"accepted":false/);
      return call('submit_reply', { body: 'I am busy at 1:30 PM on Tuesday.' }, 's4');
    },
  ]);
  const vagueResult = await runMailReply({ email }, { native: tools.native, generate: vagueModel.generate });
  assert.equal(vagueResult.body, 'I am busy at 1:30 PM on Tuesday.');
});

test('instructions enforce owner-note execution, perspective, greeting/sign-off, and picker abstention rules', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const nonPicker = scripted([call('submit_reply', { body: 'Yes.' }, 's1')]);
  await runMailReply({ email, picker: false, task: 'Write my reply.' }, { native: natives().native, generate: nonPicker.generate });
  assert.match(nonPicker.requests[0].instructions, /authoritative/);
  assert.match(nonPicker.requests[0].instructions, /In terse owner notes, shorthand/);
  assert.match(nonPicker.requests[0].instructions, /Address the actual human correspondent in 'from'/);
  assert.match(nonPicker.requests[0].instructions, /thank the recipient for an introduction/);
  assert.match(nonPicker.requests[0].instructions, /Owner voice greeting and sign-off/);

  let retryMessage = '';
  const interactiveRetry = scripted([
    call('submit_reply', { body: 'It costs $40.' }, 'r1'),
    (request) => {
      retryMessage = (request.messages.at(-1) as { text: string }).text;
      return call('submit_reply', { body: 'Yes.' }, 'r2');
    },
  ]);
  const retryTools = natives({
    check_reply: (args) => (String(args.body ?? '').includes('$40') ? { ok: false, problem: 'Unsupported amount.' } : { ok: true, body: args.body }),
  });
  const retryResult = await runMailReply(
    { email, picker: false, task: 'Write my reply using these owner notes: yes' },
    { native: retryTools.native, generate: interactiveRetry.generate },
  );
  assert.match(retryMessage, /Revise the wording to stay faithful to the owner notes and call submit_reply again/);
  assert.equal(retryResult.body, 'Yes.');

  const pickerModel = scripted([call('no_reply_needed', { reason: 'Notice only.' }, 'n1')]);
  await runMailReply({ email, picker: true }, { native: natives().native, generate: pickerModel.generate });
  assert.match(pickerModel.requests[0].instructions, /waiting to be admitted to a meeting/);
  assert.match(pickerModel.requests[0].instructions, /requests a copy\/document\/action/);
});

void (null as unknown as NativeToolCallPart);
