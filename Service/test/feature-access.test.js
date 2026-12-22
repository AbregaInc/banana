import { test } from 'node:test';
import assert from 'node:assert/strict';
import { setup, device } from './helpers.js';
import { ACCOUNT_FEATURES, FITNESS_ACCESS, featureAllowed, featurePolicy, googleCapabilities, POLICY_TTL } from '../src/feature-access.js';
async function account(s, suffix) {
  s.google.person(`code-${suffix}`, `sub-${suffix}`, `${suffix}@plan.example`);
  return (await s.signIn(`code-${suffix}`, device(`device-${suffix}`))).json;
}
async function grant(s, id, feature, enabled = 1, expires = null) {
  await s.db.run('INSERT INTO feature_access VALUES (?, ?, ?, ?, ?) ON CONFLICT(account_id, feature) DO UPDATE SET enabled=excluded.enabled, expires_at=excluded.expires_at, updated_at=excluded.updated_at', id, feature, enabled, expires, s.now());
}
test('fitness requires its own account grant and supports revocation independently of provider grants', async () => {
  const s = setup();
  const a = await account(s, 'noor'), b = await account(s, 'other');
  await grant(s, b.account.id, 'email');
  assert.equal(await featureAllowed(s.deps, b.account.id, 'fitness'), false);
  await s.db.run('INSERT INTO fitness_access VALUES (?,1,NULL,?)', a.account.id, s.now());
  const policy = (await s.call('GET', '/v1/account', {session: a.session})).json.featureAccess;
  assert.deepEqual(policy.enabled, ['fitness']);
  assert.deepEqual(policy.persistent, ['fitness']);
  assert.equal(await featureAllowed(s.deps, a.account.id, 'fitness'), true);
  assert.deepEqual((await featurePolicy(s.deps, b.account.id)).enabled, ['email']);
  await s.db.run('UPDATE fitness_access SET enabled=0 WHERE account_id=?', a.account.id);
  assert.deepEqual((await featurePolicy(s.deps, a.account.id)).enabled, []);
  await s.db.run('UPDATE fitness_access SET enabled=1, expires_at=? WHERE account_id=?', s.now()+3000, a.account.id);
  assert.equal((await featurePolicy(s.deps, a.account.id)).expiresAt, s.now()+3000);
  s.advance(3000);
  assert.equal(await featureAllowed(s.deps, a.account.id, 'fitness'), false);
});
test('fitness lookup and account policy use indexed account searches', async () => {
  const s = setup();
  for (const [query, args] of [[FITNESS_ACCESS, ['account']], [ACCOUNT_FEATURES, ['account','account']]]) {
    const plan = (await s.db.all('EXPLAIN QUERY PLAN ' + query, ...args)).map(row => row.detail).join('\n');
    assert.match(plan, /SEARCH fitness_access USING INDEX/);
    assert.doesNotMatch(plan, /SCAN (fitness_access|feature_access)/);
  }
});
test('no implicit eligibility from Google login, scopes, or another account', async () => {
  const s = setup(); const a = await account(s, 'noor'), b = await account(s, 'other');
  assert.deepEqual(a.account.featureAccess.enabled, []);
  await grant(s, a.account.id, 'email');
  assert.equal(await featureAllowed(s.deps, a.account.id, 'email'), true);
  assert.equal(await featureAllowed(s.deps, b.account.id, 'email'), false);
  assert.equal(await featureAllowed(s.deps, a.account.id, 'unknown'), false);
  const response = await s.call('GET', '/v1/account', {session: a.session});
  assert.deepEqual(response.json.featureAccess.enabled, ['email']);
  assert.equal(response.json.google[0].capabilities.mailRead, false);
});
test('expiry and revocation take effect immediately and bound the client policy', async () => {
  const s = setup(); const a = await account(s, 'noor');
  await grant(s, a.account.id, 'email', 1, s.now() + 1000);
  assert.equal((await featurePolicy(s.deps, a.account.id)).expiresAt, s.now() + 1000);
  s.advance(1000);
  assert.equal(await featureAllowed(s.deps, a.account.id, 'email'), false);
  assert.deepEqual((await featurePolicy(s.deps, a.account.id)).enabled, []);
  await grant(s, a.account.id, 'email');
  assert.equal((await featurePolicy(s.deps, a.account.id)).expiresAt, s.now() + POLICY_TTL);
  await grant(s, a.account.id, 'email', 0);
  assert.equal(await featureAllowed(s.deps, a.account.id, 'email'), false);
});
test('persistent Mail stays eligible across refresh windows and ends on explicit revocation', async () => {
  const s = setup(); const a = await account(s, 'noor');
  await grant(s, a.account.id, 'email');
  await grant(s, a.account.id, 'calendarCloud', 1, s.now() + 1000);
  const first = await featurePolicy(s.deps, a.account.id);
  assert.deepEqual(first.persistent, ['email']);
  assert.equal(first.expiresAt, s.now() + 1000);
  s.advance(POLICY_TTL * 2);
  assert.equal(await featureAllowed(s.deps, a.account.id, 'email'), true);
  assert.deepEqual((await featurePolicy(s.deps, a.account.id)).persistent, ['email']);
  await grant(s, a.account.id, 'email', 0);
  assert.equal(await featureAllowed(s.deps, a.account.id, 'email'), false);
  assert.equal((await featurePolicy(s.deps, a.account.id)).persistent, undefined);
});
test('linked Google identities and other devices use the same Banana eligibility', async () => {
  const s = setup(); const a = await account(s, 'noor');
  await grant(s, a.account.id, 'email');
  s.google.person('second', 'sub-second', 'second@plan.example');
  const linked = await s.signIn('second', device('device-second'), a.session);
  assert.equal(linked.json.account.id, a.account.id);
  assert.deepEqual(linked.json.account.featureAccess.enabled, ['email']);
  const anotherDevice = await s.signIn('second', device('device-third'));
  assert.deepEqual(anotherDevice.json.account.featureAccess.enabled, ['email']);
});
test('deleting an account removes its feature grants', async () => {
  const s = setup(); const a = await account(s, 'noor');
  await grant(s, a.account.id, 'email');
  const r = await s.call('DELETE', '/v1/account', {session: a.session, body: {code: 'code-noor'}});
  assert.equal(r.status, 204);
  assert.equal((await s.db.first('SELECT COUNT(*) AS n FROM feature_access')).n, 0);
});
test('provider capabilities require a server grant and appropriate scopes', () => {
  const link = {has_token: 1, status: 'ok', scopes: 'https://www.googleapis.com/auth/calendar.events.readonly https://www.googleapis.com/auth/gmail.send'};
  assert.deepEqual(googleCapabilities(link), {calendarRead: true, calendarWrite: false, calendarList: false, mailRead: false, mailModify: false, mailSend: false},
    "Mail is gmail.modify or nothing");
  assert.deepEqual(googleCapabilities({...link, scopes: 'https://www.googleapis.com/auth/gmail.modify'}),
    {calendarRead: false, calendarWrite: false, calendarList: false, mailRead: true, mailModify: true, mailSend: true});
  for (const invalid of [{...link, has_token: 0}, {...link, status: 'refused'}]) assert.ok(Object.values(googleCapabilities(invalid)).every(v => v === false));
});
test('whatsapp feature access is independent, supports expiry and revocation, and keeps email triggers intact', async () => {
  const s = setup();
  const a = await account(s, 'noor');
  const b = await account(s, 'other');
  assert.equal(await featureAllowed(s.deps, a.account.id, 'whatsapp'), false);
  await grant(s, a.account.id, 'email');
  assert.equal(await featureAllowed(s.deps, a.account.id, 'whatsapp'), false);

  await grant(s, a.account.id, 'whatsapp');
  assert.equal(await featureAllowed(s.deps, a.account.id, 'whatsapp'), true);
  assert.equal(await featureAllowed(s.deps, b.account.id, 'whatsapp'), false);
  const policy = await featurePolicy(s.deps, a.account.id);
  assert.deepEqual(policy.enabled, ['email', 'whatsapp']);
  assert.deepEqual(policy.persistent, ['email', 'whatsapp']);

  await grant(s, a.account.id, 'whatsapp', 1, s.now() + 5000);
  const timed = await featurePolicy(s.deps, a.account.id);
  assert.equal(timed.expiresAt, s.now() + 5000);
  assert.deepEqual(timed.persistent, ['email']);
  s.advance(5000);
  assert.equal(await featureAllowed(s.deps, a.account.id, 'whatsapp'), false);
  assert.equal(await featureAllowed(s.deps, a.account.id, 'email'), true);

  await grant(s, a.account.id, 'whatsapp');
  assert.equal(await featureAllowed(s.deps, a.account.id, 'whatsapp'), true);
  await grant(s, a.account.id, 'whatsapp', 0);
  assert.equal(await featureAllowed(s.deps, a.account.id, 'whatsapp'), false);

  const before = (await s.db.first('SELECT contact_epoch FROM google_links WHERE account_id = ?', a.account.id)).contact_epoch;
  await grant(s, a.account.id, 'email', 0);
  const after = (await s.db.first('SELECT contact_epoch FROM google_links WHERE account_id = ?', a.account.id)).contact_epoch;
  assert.equal(after, before + 1);
});
