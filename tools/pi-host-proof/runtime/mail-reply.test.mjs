// node --test tools/pi-host-proof/runtime/mail-reply.test.mjs
// Bundles mail-entry.js against the reviewed upstream Pi checkout (PI_UPSTREAM, default ../pi-upstream next to
// the repository) and drives the banana-mail extension with a scripted model at the native boundary.
import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { build } from 'esbuild';

const directory = dirname(fileURLToPath(import.meta.url));
const upstream = resolve(process.env.PI_UPSTREAM ?? resolve(directory, '../../../../pi-upstream'));
const available = existsSync(resolve(upstream, 'packages/durable/src/index.ts'));
let runtime;
async function load() {
  if (runtime) return runtime;
  const packages = { 'pi-ai': 'ai', 'pi-telemetry': 'telemetry', 'pi-durable': 'durable', chord: 'chord' };
  const plugin = { name: 'upstream-source', setup(b) {
    b.onResolve({ filter: /^@earendil-works\/(pi-ai|pi-telemetry|pi-durable|chord)(\/.*)?$/ }, ({ path }) => {
      const [, name, suffix] = path.match(/^@earendil-works\/(pi-ai|pi-telemetry|pi-durable|chord)(\/.*)?$/);
      const base = resolve(upstream, 'packages', packages[name], 'src', suffix ? suffix.slice(1) : 'index');
      return { path: existsSync(base + '.ts') ? base + '.ts' : resolve(base, 'index.ts') };
    });
    b.onResolve({ filter: /^typebox$/ }, () => ({ path: resolve(upstream, 'node_modules/typebox/build/index.mjs') }));
  } };
  const outfile = resolve(mkdtempSync(resolve(tmpdir(), 'pi-mail-')), 'mail.mjs');
  await build({ entryPoints: [resolve(directory, 'mail-entry.js')], outfile, bundle: true, platform: 'node', format: 'esm',
    conditions: ['source'], plugins: [plugin], nodePaths: [resolve(upstream, 'node_modules')], logLevel: 'silent',
    banner: { js: "import { createRequire } from 'module'; const require = createRequire(import.meta.url);" } });
  runtime = await import(pathToFileURL(outfile).href);
  return runtime;
}

const email = { subject: 'Room', from: 'colleague@plan.example', account: 'noor@plan.example', to: ['colleague@plan.example'], cc: [],
  email: 'Can you confirm the room is Oak?' };
const call = (name, args, id) => ({ content: [{ type: 'toolCall', id, name, arguments: args }] });

// A scripted model: each step returns the next answer; requests are recorded.
function scripted(steps) {
  const requests = [];
  let index = 0;
  const generate = async (request) => {
    requests.push(request);
    const step = steps[Math.min(index++, steps.length - 1)];
    return typeof step === 'function' ? step(request, index) : step;
  };
  return { generate, requests };
}
function natives(handlers = {}) {
  const calls = [];
  const native = async (name, args) => {
    calls.push({ name, args });
    if (handlers[name]) return handlers[name](args);
    if (name === 'check_reply') return { ok: true };
    if (name === 'check_picker') return { ok: true, picker: { reply: 'needed', questions: args.questions } };
    return { records: [{ kind: 'selectedMessage', from: 'owner', subject: 'Room', text: 'Earlier note.' }] };
  };
  return { native, calls };
}

test('a checked reply becomes the body; required tool choice and reasoning budget reach the native model', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const model = scripted([call('read_thread', {}, 'r1'), call('submit_reply', { body: ' Yes, it is Oak. ' }, 's1')]);
  const tools = natives();
  const result = await runMailReply({ task: 'Write my reply.', email, provider: 'mac-local', modelId: 'test-model', thinking: 'low', reasoningBudget: 1024 },
    { native: tools.native, generate: model.generate });
  assert.deepEqual(result, { body: 'Yes, it is Oak.' });
  assert.deepEqual(tools.calls.map(c => c.name), ['read_thread', 'check_reply']);
  for (const request of model.requests) {
    assert.equal(request.toolChoice, 'required');
    assert.equal(request.reasoningBudget, 1024);
    assert.equal(request.backend, 'mac-local');
    assert.equal(request.reasoning, 'low');
  }
  assert.deepEqual(model.requests[0].tools.map(t => t.name).sort(), ['ask_owner', 'check_time', 'find_free_time', 'no_reply_needed', 'read_attachments', 'read_thread', 'search_mail', 'submit_reply']);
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
  const model = scripted([call('submit_reply', { body: 'It costs $40.' }, 's1'), (request) => {
    const last = request.messages.at(-1);
    assert.equal(last.role, 'toolResult');
    assert.match(last.text, /"accepted":false/);
    return call('ask_owner', { questions: [{ question: 'Is the room Oak?', control: 'yes_no', options: [], quote: 'Can you confirm the room is Oak?' }] }, 'a1');
  }]);
  const tools = natives({ check_reply: () => ({ ok: false, problem: 'Unsupported amount.' }) });
  const result = await runMailReply({ email }, { native: tools.native, generate: model.generate });
  assert.equal(result.reply, 'needed');
  assert.deepEqual(result.questions.map(q => q.control), ['yes_no']);
});

test('no_reply_needed maps to noReply with the reason', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const model = scripted([call('no_reply_needed', { reason: 'A shipping notice.' }, 'n1')]);
  assert.deepEqual(await runMailReply({ email }, { native: natives().native, generate: model.generate }), { noReply: true, reason: 'A shipping notice.' });
});

test('a picker with no grounded question is refused and the model must try again', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const model = scripted([call('ask_owner', { questions: [{ question: 'What?', control: 'text', options: [], quote: 'not in mail' }] }, 'a1'),
    call('submit_reply', { body: 'Yes.' }, 's1')]);
  const tools = natives({ check_picker: () => ({ ok: true, picker: { reply: 'needed', questions: [] } }) });
  assert.deepEqual(await runMailReply({ email }, { native: tools.native, generate: model.generate }), { body: 'Yes.' });
});

test('reads past the budget tell the model to finish without calling Banana', { skip: !available }, async () => {
  const { runMailReply } = await load();
  let reads = 0;
  const model = scripted([(request) => reads++ < 8 ? call('search_mail', { query: 'oak room' }, 'q' + reads) : call('submit_reply', { body: 'Yes.' }, 's1')]);
  const tools = natives();
  const result = await runMailReply({ email }, { native: tools.native, generate: model.generate });
  assert.deepEqual(result, { body: 'Yes.' });
  assert.equal(tools.calls.filter(c => c.name === 'search_mail').length, 6);
  assert.match(model.requests[7].messages.at(-1).text, /Limit reached/);
});

test('rejected checks past the budget stop reaching Banana', { skip: !available }, async () => {
  const { runMailReply } = await load();
  let tries = 0;
  const model = scripted([() => tries++ < 5 ? call('submit_reply', { body: 'It costs $40.' }, 's' + tries) : call('no_reply_needed', { reason: 'Gave up.' }, 'n1')]);
  const tools = natives({ check_reply: () => ({ ok: false, problem: 'Unsupported amount.' }) });
  const result = await runMailReply({ email }, { native: tools.native, generate: model.generate });
  assert.equal(tools.calls.filter(c => c.name === 'check_reply').length, 4);
  assert.deepEqual(result, { noReply: true, reason: 'Gave up.' });
});

test('a model that stops without a finishing tool is nudged once, then the run ends without an outcome', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const model = scripted([{ content: [{ type: 'text', text: 'Sure, here is a reply.' }] }]);
  const result = await runMailReply({ email }, { native: natives().native, generate: model.generate });
  assert.equal(model.requests.length, 2, 'one continuation, not a loop');
  assert.match(model.requests[1].messages.map(m => m.text ?? '').join('\n'), /You have not finished/);
  assert.ok(result.error);
});

test('a nudged model can still finish', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const model = scripted([{ content: [{ type: 'text', text: 'Thinking.' }] }, call('submit_reply', { body: 'Yes.' }, 's1')]);
  assert.deepEqual(await runMailReply({ email }, { native: natives().native, generate: model.generate }), { body: 'Yes.' });
});

test('a proposed time is checked on the calendar before the reply; day words go to native code unchanged', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const model = scripted([call('check_time', { day: 'Tuesday', start: '15:00', durationMinutes: 45 }, 'c1'), (request) => {
    assert.match(request.messages.at(-1).text, /"available":false/);
    return call('find_free_time', { date: 'Tuesday', durationMinutes: 45 }, 'f1');
  }, call('submit_reply', { body: 'Tuesday at 3 does not work for me; could we do 16:00?' }, 's1')]);
  const tools = natives({ check_time: () => ({ available: false, answer: 'You have a conflict.' }),
    find_free_time: () => ({ windows: [{ date: '2026-11-24', start: '16:00', end: '17:00' }] }) });
  const result = await runMailReply({ email }, { native: tools.native, generate: model.generate });
  assert.equal(result.body, 'Tuesday at 3 does not work for me; could we do 16:00?');
  assert.deepEqual(tools.calls.map(c => c.name), ['check_time', 'find_free_time', 'check_reply']);
  assert.deepEqual(tools.calls[0].args, { day: 'Tuesday', start: '15:00', durationMinutes: 45 });
});

test('calendar reads have their own budget', { skip: !available }, async () => {
  const { runMailReply } = await load();
  let n = 0;
  const model = scripted([() => n++ < 6 ? call('find_free_time', { date: 'today' }, 'f' + n) : call('submit_reply', { body: 'Yes.' }, 's1')]);
  const tools = natives({ find_free_time: () => ({ windows: [] }) });
  await runMailReply({ email }, { native: tools.native, generate: model.generate });
  assert.equal(tools.calls.filter(c => c.name === 'find_free_time').length, 4);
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
  assert.deepEqual(tools.calls[0].args.questions[0].options, []);
});

test('mode new uses compose instructions, omits reply-only tools, adopts sanitized check.body, and forwards temperature 0.4', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const model = scripted([call('submit_reply', { body: 'Hi team, let us meet tomorrow.\n\nBest,\nNoor' }, 's1')]);
  const tools = natives({
    check_reply: () => ({ ok: true, body: 'Hi team, let us meet tomorrow.' }),
  });
  const result = await runMailReply({
    task: 'Write an invite to the team.',
    email: { subject: 'Sync', from: '', account: 'noor@plan.example', to: ['team@plan.example'], cc: [], mode: 'new', email: '' },
    provider: 'mac-local',
    modelId: 'test-model',
    temperature: 0.4,
  }, { native: tools.native, generate: model.generate });
  assert.deepEqual(result, { body: 'Hi team, let us meet tomorrow.' });
  assert.equal(model.requests[0].temperature, 0.4);
  assert.match(model.requests[0].instructions, /writing a new email/);
  assert.deepEqual(model.requests[0].tools.map(t => t.name).sort(), ['ask_owner', 'check_time', 'find_free_time', 'search_mail', 'submit_reply']);
});

test('repeated submit_reply past check limit terminates instead of spinning', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const model = scripted([call('submit_reply', { body: 'It costs $40.' }, 's1')]);
  const tools = natives({ check_reply: () => ({ ok: false, problem: 'Unsupported amount.' }) });
  const result = await runMailReply({ email }, { native: tools.native, generate: model.generate });
  assert.equal(tools.calls.filter(c => c.name === 'check_reply').length, 4);
  assert.equal(model.requests.length, 6);
  assert.ok(result.error);
});

test('non-picker mail mode omits no_reply_needed mentions while picker mode uses picker instructions', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const nonPicker = scripted([call('submit_reply', { body: 'Yes.' }, 's1')]);
  await runMailReply({ email, picker: false, task: 'Write my reply.' }, { native: natives().native, generate: nonPicker.generate });
  assert.doesNotMatch(nonPicker.requests[0].instructions, /no_reply_needed/);
  assert.match(nonPicker.requests[0].instructions, /use them directly without blocking on the calendar/);
  assert.ok(!nonPicker.requests[0].tools.some(t => t.name === 'no_reply_needed'));

  const pickerModel = scripted([call('no_reply_needed', { reason: 'Notice only.' }, 'n1')]);
  await runMailReply({ email, picker: true }, { native: natives().native, generate: pickerModel.generate });
  assert.match(pickerModel.requests[0].instructions, /quick controls/);
  assert.doesNotMatch(pickerModel.requests[0].instructions, /merely for reassurance/);
  assert.ok(pickerModel.requests[0].tools.some(t => t.name === 'no_reply_needed'));
});

test('picker submit_reply failure hints ask_owner and repeated ask_owner failure terminates boundedly', { skip: !available }, async () => {
  const { runMailReply } = await load();
  const rejectReply = scripted([
    call('submit_reply', { body: 'Approved your refund.' }, 's1'),
    call('no_reply_needed', { reason: 'Done.' }, 'n1'),
  ]);
  const replyTools = natives({ check_reply: () => ({ ok: false, problem: 'Only owner can confirm.' }) });
  await runMailReply({ email, picker: true }, { native: replyTools.native, generate: rejectReply.generate });
  const hintMsg = rejectReply.requests[1].messages.at(-1).text;
  assert.match(hintMsg, /call ask_owner instead/);

  const badPicker = scripted([call('ask_owner', { questions: [{ question: 'Too long', control: 'text', quote: 'Can you confirm the room is Oak?' }] }, 'a1')]);
  const pickerTools = natives({ check_picker: () => ({ ok: false, problem: 'Keep each question concise (3-140 characters, under 12 words).' }) });
  const res = await runMailReply({ email, picker: true }, { native: pickerTools.native, generate: badPicker.generate });
  assert.equal(pickerTools.calls.filter(c => c.name === 'check_picker').length, 4);
  assert.equal(badPicker.requests.length, 6);
  assert.match(badPicker.requests[1].messages.at(-1).text, /140 characters/);
  assert.ok(res.error);
});

test('provider error messages preserve Error.message without a leading Error prefix', { skip: !available }, async () => {
  const { mailProvider } = await load();
  const { model, provider } = mailProvider(
    { provider: 'mac-local', modelId: 'test-model' },
    async () => { throw new Error('The local model returned an empty response.'); }
  );
  const events = provider.streamSimple(model, {
    messages: [{ role: 'user', content: 'Hi', timestamp: 1 }],
    tools: [{ name: 'submit_reply', description: 'Submit', parameters: { type: 'object', properties: {} } }],
  });
  const result = await events.result();
  assert.equal(result.stopReason, 'error');
  assert.equal(result.errorMessage, 'The local model returned an empty response.');
});
