import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { configFrom } from '../src/config.js';
import { featureAllowed, featurePolicy, POLICY_TTL } from '../src/feature-access.js';
import { mailWriteLink } from '../src/mail-grant.js';
import { PRODUCTION_CONTACT_ACCESS, senderImages } from '../src/sender-images.js';
import { createVault } from '../src/crypto.js';
import { setup, device } from './helpers.js';

const production = { productionFeatures: true };
const released = ['calendarCloud', 'email'];
const headers = { 'X-Banana-Calendar-Transport': 'cloud' };

test('only the production deployment uses the universal module set', () => {
  const file = readFileSync(new URL('../wrangler.toml', import.meta.url), 'utf8');
  assert.match(file, /\[vars\]\nDISTRIBUTION_CHANNEL = "production"/);
  assert.match(file, /\[env\.beta\.vars\]\nDISTRIBUTION_CHANNEL = "beta"/);
  for (const channel of ['production', 'beta', undefined, 'unknown']) {
    assert.equal(configFrom({ DISTRIBUTION_CHANNEL: channel }).productionFeatures, channel === 'production');
  }
  const result = spawnSync('python3', ['tools/feature-access.py', '--environment', 'stable', '--account',
    'noor', '--feature', 'email', '--access', 'grant'], {encoding:'utf8', cwd:new URL('../', import.meta.url)});
  assert.equal(result.status, 2);
  assert.match(result.stderr, /invalid choice/);
});

test('all production accounts have the same features without consulting grant rows or other devices', async () => {
  const deps = { config: production, now: () => 500 };
  for (const id of ['new', 'returning']) {
    assert.deepEqual(await featurePolicy(deps, id), {
      version: 1, issuedAt: 500, expiresAt: 500 + POLICY_TTL, enabled: released, persistent: released
    });
    for (const feature of [...released, 'whatsapp', 'fitness', 'unknown']) {
      assert.equal(await featureAllowed(deps, id, feature), released.includes(feature));
    }
  }
  assert.deepEqual((await featurePolicy(deps, null)).enabled, []);
  assert.equal(await featureAllowed(deps, '', 'email'), false);
});

test('production ignores stale trials and still requires Google consent for the signed-in mailbox', async () => {
  const s = setup({config:production});
  s.google.person('one', 'sub-one', 'noor@plan.example', 'refresh-one',
    {scopes:'openid email https://www.googleapis.com/auth/gmail.modify'});
  s.google.person('two', 'sub-two', 'other@plan.example');
  const a = (await s.call('POST', '/v1/google', {headers, body:{code:'one', device:device('device-one')}})).json;
  const b = (await s.call('POST', '/v1/google', {headers, body:{code:'two', device:device('device-two')}})).json;
  for (const person of [a, b]) {
    assert.deepEqual(person.account.featureAccess.enabled, released);
    for (const feature of ['email', 'whatsapp']) {
      await s.db.run('INSERT INTO feature_access VALUES (?,?,?,NULL,?)', person.account.id, feature, Number(feature === 'whatsapp'), s.now());
    }
    const refreshed = await s.call('GET', '/v1/account', {session:person.session, headers});
    assert.deepEqual(refreshed.json.featureAccess.enabled, released);
  }
  assert.ok(await mailWriteLink(s.deps, a.account.id, 'noor@plan.example'));
  assert.equal(await mailWriteLink(s.deps, b.account.id, 'noor@plan.example'), null);
  assert.equal(await mailWriteLink(s.deps, b.account.id, 'other@plan.example'), null);
  assert.equal((await s.call('GET', '/v1/account')).status, 401);
});

test('the same account keeps direct Calendar on older apps without withholding Mail or changing Beta', async () => {
  const s = setup({config:production});
  s.google.person('legacy', 'legacy-sub', 'noor@plan.example');
  const {account, session} = (await s.signIn('legacy', device('device-legacy'))).json;
  assert.deepEqual(account.featureAccess.enabled, ['email']);
  for (const transport of [undefined, 'direct', 'cloud', 'unknown', 'cloud']) {
    const requestHeaders = transport ? {'X-Banana-Calendar-Transport':transport} : {};
    const result = await s.call('GET', '/v1/account', {session, headers:requestHeaders});
    const features = result.json.featureAccess;
    assert.deepEqual(features.enabled, transport === 'cloud' ? released : ['email']);
    assert.deepEqual(features.persistent, features.enabled);
    assert.equal(await featureAllowed(s.deps, account.id, 'calendarCloud'), true);
    assert.equal(await mailWriteLink(s.deps, account.id, 'noor@plan.example'), null);
  }
  const beta = setup();
  beta.google.person('beta', 'beta-sub', 'noor@plan.example');
  const betaUser = (await beta.signIn('beta', device('device-beta'))).json;
  const result = await beta.call('GET', '/v1/account', {session:betaUser.session, headers});
  assert.deepEqual(result.json.featureAccess.enabled, []);
});

test('production sender photos require a live Contacts grant and current epoch, using indexed lookup', async () => {
  const s = setup({config:production});
  s.google.person('contacts', 'photo-sub', 'noor@plan.example', 'refresh-contacts',
    {scopes:'https://www.googleapis.com/auth/gmail.modify https://www.googleapis.com/auth/contacts.readonly'});
  const {account} = (await s.signIn('contacts', device('device-photos'))).json;
  const link = await s.db.first("SELECT * FROM google_links WHERE account_id=?", account.id);
  const args = [account.id, link.sub, link.contact_epoch];
  const sql = 'SELECT ' + PRODUCTION_CONTACT_ACCESS + ' AS allowed';
  const plan = (await s.db.all('EXPLAIN QUERY PLAN ' + sql, ...args)).map(r => r.detail).join(' ');
  assert.match(plan, /SEARCH g USING/);
  assert.doesNotMatch(plan, /SCAN g\b/);
  assert.equal((await s.db.first(sql, ...args)).allowed, 1);
  assert.equal((await s.db.first(sql, 'another', ...args.slice(1))).allowed, 0);
  assert.equal((await s.db.first(sql, account.id, link.sub, link.contact_epoch + 1)).allowed, 0);
  s.google.contacts = async () => ({people:[]});
  const images = senderImages(s.deps, createVault(s.deps.config.tokenKey, s.deps.random));
  await images.syncContacts(account.id);
  assert.equal(await s.count('sender_contact_syncs'), 1);
  await s.db.run("UPDATE google_links SET scopes='' WHERE account_id=?", account.id);
  assert.equal((await s.db.first(sql, ...args)).allowed, 0);
});
