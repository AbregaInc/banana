import test from 'node:test';
import assert from 'node:assert/strict';
import { setup, device, START } from './helpers.js';
import { podcastsView, PODCAST_PAGE_SIZE } from '../public/app/assets/podcasts-view.js';
import { parseFilters, prepareFilters } from '../public/app/assets/live-filters.js';
import { emptyPolicy } from '../src/web/sharing-policy.js';
import { memoryEmail } from '../src/booking/email.js';

function createFakeRoot() {
  let tabsRef = null;
  let tabButtons = [];
  const panel = {
    attrs: new Map(),
    innerHTML: '',
    setAttribute(k, v) { this.attrs.set(k, String(v)); },
    getAttribute(k) { return this.attrs.get(k) ?? null; },
  };
  const root = {
    get tabs() { return tabsRef; },
    get tabButtons() { return tabButtons; },
    get panel() { return panel; },
    mount(html) {
      const match = html.match(/^(<div class="tabs"[\s\S]*?<\/div>)<div id="podcast-panel">([\s\S]*)<\/div>$/);
      assert.ok(match, 'expected tabs bar and #podcast-panel wrapper');
      tabsRef = { html: match[1] };
      tabButtons = [...match[1].matchAll(/data-podcast-tab="([^"]+)" aria-pressed="([^"]+)"/g)].map((m) => {
        const attrs = new Map([['data-podcast-tab', m[1]], ['aria-pressed', m[2]]]);
        return {
          dataset: { podcastTab: m[1] },
          setAttribute(k, v) { attrs.set(k, String(v)); },
          getAttribute(k) { return attrs.get(k) ?? null; },
        };
      });
      panel.innerHTML = match[2];
    },
    querySelector(selector) {
      if (selector === '#podcast-panel') return tabsRef ? panel : null;
      return null;
    },
    querySelectorAll(selector) {
      if (selector === '[data-podcast-tab]') return tabButtons;
      return [];
    },
  };
  return root;
}

async function seedPodcastsFixture() {
  const s = setup({ deps: { email: memoryEmail({ enabled: true, log: false }) } });
  s.google.person('noor', 'noor-sub', 'noor@plan.example', null, { name: 'Noor Haddad' });
  const who = (await s.signIn('noor', device('phone-noor-0001'))).json;
  const space = `sp_${who.account.id}`;
  const stub = s.deps.spaces.get(space);

  const batch = [];
  const clk = `${s.now()}.0000.phone`;
  const mkClocks = (obj) => Object.fromEntries(Object.keys(obj).map((k) => [k, clk]));

  for (let i = 0; i < 120; i++) {
    const id = `listen-${String(i).padStart(3, '0')}`;
    const epId = `ep-${String(i).padStart(3, '0')}`;
    const ts = START + i * 3_600_000;
    const set = {
      episodeID: epId,
      episodeTitle: `Episode ${String(i).padStart(3, '0')}: Topic ${i % 7}`,
      podcastTitle: `Show ${String(i % 10).padStart(2, '0')}`,
      date: ts,
      endedAt: ts + 1_800_000,
    };
    batch.push({ type: 'podcast.listen', id, set, clocks: mkClocks(set) });
  }
  for (let i = 0; i < 115; i++) {
    const id = `show-${String(i).padStart(3, '0')}`;
    const set = { title: `Podcast Show ${String(i).padStart(3, '0')}`, author: `Host ${i}` };
    batch.push({ type: 'podcast.show', id, set, clocks: mkClocks(set) });
  }
  for (let i = 10; i < 120; i++) {
    const id = `ep-${String(i).padStart(3, '0')}`;
    const set = { source: 'apple' };
    batch.push({ type: 'podcast.transcript', id, set, clocks: mkClocks(set) });
  }
  for (let i = 15; i < 120; i++) {
    const id = `ep-${String(i).padStart(3, '0')}`;
    const set = { v: { position: 600 + i * 10, completed: i % 2 === 0, updatedAt: START + i * 60_000 } };
    batch.push({ type: 'podcast.progress', id, set, clocks: mkClocks(set) });
  }
  for (let i = 0; i < batch.length; i += 200) {
    await stub.sync({ platform: 'iphone', device: 'phone-noor-0001', now: s.now(), changes: batch.slice(i, i + 200) });
  }

  async function login(code, share) {
    const start = await s.app.request(`/app/auth/google${share ? `?share=${share}` : ''}`);
    const state = new URL(start.headers.get('location')).searchParams.get('state');
    const nonce = start.headers.get('set-cookie').split(';')[0];
    const end = await s.app.request(`/v1/google/callback?${new URLSearchParams({ state, code })}`, { headers: { cookie: nonce } });
    return end.headers.getSetCookie().find((c) => c.startsWith('__Host-banana-web=')).split(';')[0];
  }
  const cookie = await login('noor');
  return { s, who, cookie, login };
}

function createHarness(s, cookie, basePath = '/app/api') {
  const requests = [];
  const cache = new Map();
  let generation = 0;
  let renderId = 0;
  let view = 'podcasts';
  let account = null;
  let query = '';
  let liveFilter = parseFilters('', 'text');
  let livePredicate = prepareFilters(liveFilter);
  let detailRecords = [];
  let lastCount = '';
  const root = createFakeRoot();

  const fields = (r) => r.fields.v && !r.fields.v.$blob && typeof r.fields.v === 'object' ? r.fields.v : r.fields;
  const sortDate = (list, key = 'date') => [...list].sort((a, b) => (Number(fields(b)[key]) || 0) - (Number(fields(a)[key]) || 0));
  const num = (v) => Number(v).toLocaleString('en-US');
  const human = (v) => String(v ?? '').replace(/[_-]/g, ' ');
  const date = (v) => String(v ?? '');
  const duration = (v) => `${Math.round(v / 60)} min`;
  const row = (r, title, sub = '') => {
    const idx = detailRecords.push(r) - 1;
    return `<button class="record" data-open="${idx}"><span class="record-title">${title}</span><span class="record-sub">${sub}</span></button>`;
  };
  const listenRow = (r) => {
    const f = fields(r);
    return row(r, f.episodeTitle || 'Listening session', f.podcastTitle || '');
  };
  const listHTML = (rows, renderer) => `<div class="record-list">${rows.map(renderer).join('')}</div>`;
  const empty = (title, desc) => `<div class="empty"><h2>${title}</h2><p>${desc}</p></div>`;
  const viewCount = (n, word = 'records') => { lastCount = `${num(n)} ${word}`; };
  const matches = (r) => {
    if (!liveFilter.terms.length) return liveFilter.version === 1 && !liveFilter.issues.length;
    return livePredicate({ text: JSON.stringify(fields(r)), date: fields(r).date });
  };

  async function apiGet(path) {
    const url = `${basePath}/${path}`;
    requests.push(url);
    const resp = await s.app.request(url, { headers: { cookie } });
    assert.equal(resp.status, 200, `expected 200 for ${url}, got ${resp.status}`);
    return resp.json();
  }

  async function displayRecords(type, limit, after = '') {
    if (account?.shared && !account.allowedTypes.includes(type)) return { records: [], next: null };
    const params = new URLSearchParams({ type, limit: String(limit), after, order: 'display' });
    const page = await apiGet(`records?${params}`);
    return { records: page.records.map((r) => ({ ...r, type })), next: page.next };
  }

  async function records(type) {
    if (account?.shared && !account.allowedTypes.includes(type)) return [];
    if (cache.has(type)) return cache.get(type);
    const all = [];
    let after = '';
    do {
      const params = new URLSearchParams({ type, after });
      const data = await apiGet(`records?${params}`);
      all.push(...data.records.map((r) => ({ ...r, type })));
      after = data.next;
    } while (after != null);
    cache.set(type, all);
    return all;
  }

  const controller = podcastsView({
    getAccount: () => account,
    getGeneration: () => generation,
    getView: () => view,
    nextPass: () => ++renderId,
    isCurrentPass: (pass) => pass === renderId,
    getFilterState: () => ({ query, liveFilter }),
    matches,
    displayRecords,
    records,
    hasCached: (type) => cache.has(type),
    fields,
    row,
    listenRow,
    listHTML,
    sortDate,
    empty,
    viewCount,
    num,
    human,
    date,
    duration,
    resetDetailRecords: () => { detailRecords = []; },
    getContentRoot: () => root,
    fallbackRender: async () => {
      const html = await controller.render(++renderId, generation);
      if (html !== undefined) root.mount(html);
    },
  });

  async function loadAccount() {
    account = await apiGet('account');
    return account;
  }

  async function renderInitial() {
    const html = await controller.render(++renderId, generation);
    if (html !== undefined) root.mount(html);
    return html;
  }

  function setSearch(nextQuery) {
    query = nextQuery;
    liveFilter = parseFilters(nextQuery, 'text');
    livePredicate = prepareFilters(liveFilter);
    controller.resetPagination();
  }

  return {
    controller,
    root,
    requests,
    cache,
    loadAccount,
    renderInitial,
    setSearch,
    getAccount: () => account,
    setAccount: (next) => { account = next; },
    getDetailRecords: () => detailRecords,
    getLastCount: () => lastCount,
    bumpGeneration: () => { generation++; cache.clear(); controller.clear(); },
    setView: (v) => { view = v; },
    nextPass: () => ++renderId,
    getGeneration: () => generation,
  };
}

const countRows = (html) => (html.match(/class="record"/g) ?? []).length;

test('podcasts: initial load sends 1 bounded order=display request, lazy-loads tabs, paginates all tabs, and preserves tab bar in place', async () => {
  const { s, cookie } = await seedPodcastsFixture();
  const h = createHarness(s, cookie);
  await h.loadAccount();
  h.requests.length = 0;

  await h.renderInitial();

  assert.equal(h.requests.length, 1);
  assert.equal(h.requests[0], `/app/api/records?type=podcast.listen&limit=${PODCAST_PAGE_SIZE}&after=&order=display`);
  assert.match(h.root.tabs.html, /History · 120/);
  assert.match(h.root.tabs.html, /Shows · 115/);
  assert.match(h.root.tabs.html, /Transcripts · 110/);
  assert.match(h.root.tabs.html, /Progress · 105/);
  assert.equal(countRows(h.root.panel.innerHTML), PODCAST_PAGE_SIZE);
  assert.equal(h.getLastCount(), '120 records');
  assert.match(h.root.panel.innerHTML, /Episode 119/);
  assert.doesNotMatch(h.root.panel.innerHTML, /data-podcast-page="-1"/);
  assert.match(h.root.panel.innerHTML, /data-podcast-page="1"/);

  const initialTabsRef = h.root.tabs;

  h.requests.length = 0;
  await h.controller.stepPage(1);
  assert.equal(h.root.tabs, initialTabsRef);
  assert.equal(h.requests.length, 1);
  assert.match(h.requests[0], /order=display/);
  assert.equal(countRows(h.root.panel.innerHTML), PODCAST_PAGE_SIZE);
  assert.match(h.root.panel.innerHTML, /Episode 089/);
  assert.match(h.root.panel.innerHTML, /data-podcast-page="-1"/);
  assert.match(h.root.panel.innerHTML, /data-podcast-page="1"/);

  h.requests.length = 0;
  await h.controller.switchTab('shows');
  assert.equal(h.root.tabs, initialTabsRef);
  assert.equal(h.root.tabButtons.find((b) => b.dataset.podcastTab === 'shows').getAttribute('aria-pressed'), 'true');
  assert.equal(h.root.tabButtons.find((b) => b.dataset.podcastTab === 'history').getAttribute('aria-pressed'), 'false');
  assert.ok(h.requests.every((u) => u.includes('type=podcast.show')));
  assert.equal(countRows(h.root.panel.innerHTML), PODCAST_PAGE_SIZE);
  assert.equal(h.getLastCount(), '115 records');
  assert.match(h.root.panel.innerHTML, /Podcast Show 000/);

  h.requests.length = 0;
  await h.controller.stepPage(1);
  assert.equal(h.requests.length, 0);
  assert.equal(countRows(h.root.panel.innerHTML), PODCAST_PAGE_SIZE);
  assert.match(h.root.panel.innerHTML, /Podcast Show 030/);

  h.requests.length = 0;
  await h.controller.switchTab('transcripts');
  assert.equal(h.root.tabs, initialTabsRef);
  assert.ok(h.requests.some((u) => u.includes('type=podcast.transcript')));
  assert.ok(h.requests.some((u) => u.includes('type=podcast.listen')));
  assert.ok(h.requests.every((u) => !u.includes('type=podcast.progress')));
  assert.equal(countRows(h.root.panel.innerHTML), PODCAST_PAGE_SIZE);
  assert.equal(h.getLastCount(), '110 records');
  assert.match(h.root.panel.innerHTML, /Episode 010: Topic/);

  h.requests.length = 0;
  await h.controller.switchTab('progress');
  assert.equal(h.root.tabs, initialTabsRef);
  assert.ok(h.requests.every((u) => u.includes('type=podcast.progress')));
  assert.equal(countRows(h.root.panel.innerHTML), PODCAST_PAGE_SIZE);
  assert.equal(h.getLastCount(), '105 records');
  assert.match(h.root.panel.innerHTML, /Episode 119: Topic/);

  h.requests.length = 0;
  await h.controller.switchTab('shows');
  assert.equal(h.requests.length, 0);
  assert.equal(countRows(h.root.panel.innerHTML), PODCAST_PAGE_SIZE);
  assert.match(h.root.panel.innerHTML, /Podcast Show 000/);
});

test('podcasts: search filtering resets pagination and filters across History, Transcripts, and Progress', async () => {
  const { s, cookie } = await seedPodcastsFixture();
  const h = createHarness(s, cookie);
  await h.loadAccount();
  await h.renderInitial();
  await h.controller.stepPage(1);
  assert.equal(h.controller.page, 1);

  h.setSearch('Episode 042');
  assert.equal(h.controller.page, 0);
  await h.renderInitial();
  assert.equal(countRows(h.root.panel.innerHTML), 1);
  assert.match(h.root.panel.innerHTML, /Episode 042/);
  assert.equal(h.getLastCount(), '1 records on this page');

  await h.controller.switchTab('transcripts');
  assert.equal(countRows(h.root.panel.innerHTML), 1);
  assert.match(h.root.panel.innerHTML, /Episode 042/);
  assert.equal(h.getLastCount(), '1 records');

  await h.controller.switchTab('progress');
  assert.equal(countRows(h.root.panel.innerHTML), 1);
  assert.match(h.root.panel.innerHTML, /Episode 042/);
});

test('podcasts: shared guest views render account.counts and never fetch disallowed types', async () => {
  const { s, cookie, login } = await seedPodcastsFixture();
  s.google.person('guest', 'guest-sub', 'guest@plan.example', null, { name: 'Guest' });
  const policy = emptyPolicy();
  policy.sections.listening = true;
  const call = (method, path, body) => s.app.request(path, {
    method,
    headers: { cookie, Origin: 'https://service.test', 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  });
  const draft = await (await call('POST', '/app/api/shares', { email: 'guest@plan.example', policy })).json();
  await call('POST', `/app/api/shares/${draft.id}/preview`, { version: draft.version });
  await call('POST', `/app/api/shares/${draft.id}/send`, { version: draft.version });
  const guestCookie = await login('guest', draft.id);

  const h = createHarness(s, guestCookie, `/app/api/shared/${draft.id}`);
  const sharedAccount = await h.loadAccount();
  assert.equal(sharedAccount.shared, true);
  h.requests.length = 0;

  await h.renderInitial();
  assert.equal(h.requests.length, 1);
  assert.equal(h.requests[0], `/app/api/shared/${draft.id}/records?type=podcast.listen&limit=${PODCAST_PAGE_SIZE}&after=&order=display`);
  assert.match(h.root.tabs.html, /History · 120/);
  assert.match(h.root.tabs.html, /Shows · 115/);
  assert.match(h.root.tabs.html, /Transcripts · 110/);
  assert.match(h.root.tabs.html, /Progress · 105/);

  h.setAccount({ ...sharedAccount, allowedTypes: ['podcast.listen'], counts: { 'podcast.listen': 120 } });
  h.cache.clear();
  h.requests.length = 0;
  await h.controller.switchTab('shows');
  assert.equal(h.requests.length, 0);
  assert.equal(countRows(h.root.panel.innerHTML), 0);
  assert.match(h.root.panel.innerHTML, /Shared listening appears after/);
});

test('podcasts: stale async responses are discarded on tab switch and generation change', async () => {
  let resolveSlow;
  let currentPass = 0;
  let generation = 0;
  const root = createFakeRoot();
  const detailRecords = [];
  const controller = podcastsView({
    getAccount: () => ({ counts: { 'podcast.listen': 2, 'podcast.show': 1 } }),
    getGeneration: () => generation,
    getView: () => 'podcasts',
    nextPass: () => ++currentPass,
    isCurrentPass: (p) => p === currentPass,
    getFilterState: () => ({ query: '', liveFilter: parseFilters('', 'text') }),
    matches: () => true,
    displayRecords: async () => new Promise((resolve) => { resolveSlow = resolve; }),
    records: async (type) => type === 'podcast.show' ? [{ id: 's1', type, fields: { title: 'Fast Show', author: 'Host' } }] : [],
    hasCached: () => false,
    fields: (r) => r.fields,
    row: (r, title) => { detailRecords.push(r); return `<button class="record">${title}</button>`; },
    listenRow: (r) => { detailRecords.push(r); return `<button class="record">${r.fields.episodeTitle}</button>`; },
    listHTML: (rows, fn) => `<div class="record-list">${rows.map(fn).join('')}</div>`,
    sortDate: (l) => l,
    empty: (t) => `<div class="empty">${t}</div>`,
    viewCount: () => {},
    num: (n) => String(n),
    human: (v) => String(v),
    date: (v) => String(v),
    duration: (v) => String(v),
    resetDetailRecords: () => { detailRecords.length = 0; },
    getContentRoot: () => root,
    fallbackRender: () => {},
  });

  root.mount('<div class="tabs"><button data-podcast-tab="history" aria-pressed="true">History · 2</button><button data-podcast-tab="shows" aria-pressed="false">Shows · 1</button></div><div id="podcast-panel"></div>');
  const slowRender = controller.render(++currentPass, generation);
  await controller.switchTab('shows');
  assert.match(root.panel.innerHTML, /Fast Show/);

  resolveSlow({ records: [{ id: 'l1', type: 'podcast.listen', fields: { episodeTitle: 'Stale Episode' }, cursor: '[1,"l1"]' }], next: null });
  const staleResult = await slowRender;
  assert.equal(staleResult, undefined);
  assert.match(root.panel.innerHTML, /Fast Show/);
  assert.doesNotMatch(root.panel.innerHTML, /Stale Episode/);

  generation++;
  controller.clear();
  assert.equal(controller.page, 0);
});
