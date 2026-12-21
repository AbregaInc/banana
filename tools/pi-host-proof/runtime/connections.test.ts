import { strict as assert } from 'node:assert';
import { test } from 'node:test';
import { attachConnection, connectedAction, detachConnection, withConnection } from './connections.ts';
import type { NativeGenerateFn, NativeModelRequest } from './types.ts';

const tools = [{ name: 'find.openings', parameters: { type: 'object' } }];
const original = { name: 'day_plan', parameters: {} };
const base: NativeModelRequest = {
  instructions: 'current date',
  messages: [{ role: 'user', text: 'private prior question' }, { role: 'user', text: 'Find an opening Friday' }],
  tools: [original, { name: connectedAction, parameters: {} }],
};
const blocked: NativeGenerateFn = async () => { throw new Error('unexpected model invocation'); };

test('normal chats continue through Banana routing with no connection tools', async () => {
  await withConnection(base, blocked, async request => {
    assert.deepEqual(request.tools, [original]);
    assert.deepEqual(request.messages, base.messages);
    return { content: [] };
  });
});

test('a selected source uses only its tool schemas and ties a follow-up to the matching call', async () => {
  const marker = attachConnection(JSON.stringify({ ticket: 'abc', tools }));
  const input = { ...base, instructions: marker };
  const first = await withConnection(input, async request => {
    assert.deepEqual(request.messages, [base.messages.at(-1)]);
    assert.deepEqual(request.tools.map(tool => tool.name), ['source_0_find_openings']);
    return { content: [{ type: 'toolCall', name: request.tools[0].name, arguments: { day: 'Friday' }, id: 'one' }] };
  }, blocked);
  assert.deepEqual(first.content, [{ type: 'toolCall', name: connectedAction, id: 'one',
    arguments: { source: '', ticket: 'abc', activity: 'abc-0', action: 'find.openings', input: '{"day":"Friday"}' } }]);
  const next: NativeModelRequest = { ...input, messages: [...input.messages, { role: 'assistant', content: first.content },
    { role: 'toolResult', toolCallId: 'one', toolName: connectedAction, text: '{"result":"11 am"}' }] };
  await withConnection(next, async request => {
    assert.equal(request.messages.length, 3);
    assert.equal(request.messages[2].role, 'toolResult');
    assert(!JSON.stringify(request).includes('private prior'));
    assert(!JSON.stringify(request).includes('ticket'));
    return { content: [{ type: 'text', text: '11 am' }] };
  }, blocked);
  detachConnection(marker);
  await assert.rejects(withConnection(next, blocked, blocked), /Reselect/);
});

test('model cannot escape to other tools or retry after skip', async () => {
  const marker = attachConnection(JSON.stringify({ ticket: 'second', tools }));
  const request = { ...base, instructions: marker };
  await assert.rejects(withConnection(request, async () => ({
    content: [{ type: 'toolCall', id: '1', name: 'day_plan', arguments: {} }],
  }), blocked), /Invalid/);
  const result = await withConnection({ ...request, messages: [...request.messages, {
    role: 'toolResult', toolName: connectedAction, text: '{"stopped":true,"reason":"Skipped"}',
  }] }, blocked, blocked);
  assert.equal(result.content[0].type, 'text');
  detachConnection(marker);
});

test('a follow-up can refer to the last answer only when the source and conversation match', async () => {
  const marker = attachConnection(JSON.stringify({ ticket: 'follow-up', tools, previous: 'previous' }));
  const previous: NativeModelRequest = { ...base, instructions: marker, messages: [
    { role: 'user', text: 'Find an opening on Monday' },
    { role: 'assistant', content: [{ type: 'toolCall', id: 'call', name: connectedAction, arguments: { ticket: 'previous' } }] },
    { role: 'toolResult', toolName: connectedAction, text: 'private raw response' },
    { role: 'assistant', content: [{ type: 'text', text: 'Monday at noon.' }] },
    { role: 'user', text: 'And Friday?' },
  ] };
  await withConnection(previous, async request => {
    assert.equal(request.messages.length, 3);
    assert.equal(request.messages[1].role, 'assistant');
    assert(!JSON.stringify(request.messages).includes('private raw'));
    return { content: [] };
  }, blocked);
  detachConnection(marker);
});
