import { test } from 'node:test';
import assert from 'node:assert/strict';
import { performanceRows } from '../src/performance.js';
import { setup, DAY } from './helpers.js';
import { runJob } from '../src/job.js';

const payload = { schema: '1', operation: 'tool', name: 'read_note', outcome: 'success', memory: '16-23', thermal: 'nominal', lowPower: 'off', duration: '100-499', inputBytes: '1-256', outputBytes: '257-1024', count: 4 };
const batch = p => ({ platform: 'mac', channel: 'appstore', version: '1.0 (1)', os: '27', reports: [{ kind: 'performance', payload: p }] });

test('accepts new measurement values without a schema rollout and projects measurement fields', () => {
  const rows = performanceRows(batch({ ...payload, engine: 'new-runtime', duration: 122, prompt: 'private' }));
  assert.equal(rows[0].kind, 'performance');
  assert.equal(JSON.parse(rows[0].payload).engine, 'new-runtime');
  assert.equal(JSON.parse(rows[0].payload).duration, 122);
  assert.equal(JSON.parse(rows[0].payload).prompt, undefined);
  assert.equal(performanceRows({ platform: 'mac' }), null);
});

test('anonymous performance endpoint stores summaries without an account and retains them beyond 90 days', async () => {
  const s = setup();
  s.advance(123456);
  assert.equal((await s.call('POST', '/v1/performance', { body: batch(payload), session: 'irrelevant-invalid-session' })).status, 204);
  const rows = await s.db.all('SELECT * FROM diagnostics');
  assert.equal(rows.length, 1);
  assert.equal(rows[0].received_at % DAY, 0);
  assert.equal(JSON.parse(rows[0].payload).count, 4);
  assert.deepEqual(Object.keys(rows[0]).sort(), ['channel', 'id', 'kind', 'os', 'payload', 'platform', 'received_at', 'signature', 'version']);
  const plan = await s.db.all("EXPLAIN QUERY PLAN DELETE FROM diagnostics WHERE received_at < ? AND kind <> 'performance'", s.now());
  assert.ok(plan.some(row => row.detail.includes('diagnostics_received')));
  s.advance(91 * DAY);
  await runJob(s.deps);
  assert.equal(await s.count('diagnostics'), 1);
});
