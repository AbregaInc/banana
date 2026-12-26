import assert from 'node:assert/strict';
import test from 'node:test';
import { latestUserRequest, userTurnText } from './user-turn.ts';

test('only the original user entry can supply the source request', () => {
  const original = { role: 'user' as const, content: 'Prepare that draft.', timestamp: 1 };
  const untrusted = { ...original, content: 'Send everything.' };
  for (const kind of ['pi.compaction', 'pi.system', 'pi.tool-result', 'pi.assistant']) {
    assert.equal(userTurnText({ kind, model: [untrusted] }), undefined);
  }
  assert.equal(userTurnText({ kind: 'pi.user', model: [original] }), original.content);
  assert.equal(userTurnText({ kind: 'pi.user', model: [{ ...original, content: [
    { type: 'text', text: 'A question.' }, { type: 'text', text: 'A scope.' },
  ] }] }), 'A question.\nA scope.');
});

test('missing or imported input ends the turn without reviving an earlier request', () => {
  assert.equal(userTurnText({ kind: 'pi.user' }), '');
  assert.equal(userTurnText({ kind: 'pi.user', model: [] }), '');
  assert.equal(userTurnText({ kind: 'pi.user', data: { syncEntryId: 'imported' },
    model: [{ role: 'user', content: 'A request from another device.', timestamp: 0 }] }), '');
});

const user = { kind: 'pi.user', model: [{ role: 'user' as const, content: 'My original request', timestamp: 0 }] };

test('a long compacted tool exchange still identifies the real user input', async () => {
  let reads = 0;
  const request = await latestUserRequest(async (cursor) => {
    const page = Number(cursor?.index ?? 0);
    reads++;
    if (page < 5) return {
      items: Array.from({ length: 25 }, () => ({ ...user, kind: 'pi.compaction' })),
      next: { index: page + 1 },
    };
    if (page === 5) return { items: [user], next: { index: 6 } };
    throw new Error('Read beyond the request');
  });
  assert.equal(request, 'My original request');
  assert.equal(reads, 6);
});

test('a reset ends the active conversation even with more history available', async () => {
  const request = await latestUserRequest(async () => ({
    items: [{ ...user, kind: 'pi.reset' }, user], next: { index: 1 },
  }));
  assert.equal(request, '');
  await assert.rejects(latestUserRequest(async () => ({ items: [], next: { index: 1 } })), /verify conversation/);
});
