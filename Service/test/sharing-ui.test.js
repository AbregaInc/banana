import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { sharingControls } from '../public/app/assets/sharing.js';
import { shareFeedControls } from '../public/app/assets/share-feeds.js';

const esc = v => String(v ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

function parseAttrs(raw) {
  const attrs = new Map();
  const re = /([a-zA-Z0-9_-]+)(?:="([^"]*)"|='([^']*)')?/g;
  let m;
  while ((m = re.exec(raw))) {
    attrs.set(m[1], m[2] ?? m[3] ?? '');
  }
  return attrs;
}

function createFakeDOM() {
  let activeElement = null;

  class FakeElement {
    constructor(tag, attrs = new Map(), parent = null) {
      this.tagName = tag.toUpperCase();
      this.attrs = new Map(attrs);
      this.children = [];
      this.parentElement = parent;
      this.isConnected = true;
      this._text = '';
      this.disabled = this.attrs.has('disabled');
      this.checked = this.attrs.has('checked');
      this.open = this.attrs.has('open');
      this.hidden = this.attrs.has('hidden');
      this.value = this.attrs.get('value') ?? '';
      this.dataset = new Proxy({}, {
        get: (_, prop) => {
          const attr = 'data-' + String(prop).replace(/[A-Z]/g, c => '-' + c.toLowerCase());
          return this.attrs.has(attr) ? this.attrs.get(attr) : undefined;
        },
      });
    }
    get id() { return this.attrs.get('id') ?? ''; }
    get className() { return this.attrs.get('class') ?? ''; }
    get textContent() {
      return this.children.length ? this.children.map(c => c.textContent).join('') : this._text;
    }
    set textContent(v) {
      this.children = [];
      this._text = String(v ?? '');
    }
    get innerHTML() { return this._html ?? ''; }
    set innerHTML(html) {
      const detach = nodes => {
        for (const child of nodes) {
          child.parentElement = null;
          child.isConnected = false;
          detach(child.children);
        }
      };
      detach(this.children);
      this._html = String(html);
      this.children = [];
      this._text = '';
      parseHTMLInto(this, this._html);
    }
    insertAdjacentHTML(_pos, html) {
      parseHTMLInto(this, String(html));
    }
    getAttribute(name) { return this.attrs.has(name) ? this.attrs.get(name) : null; }
    setAttribute(name, val) { this.attrs.set(name, String(val)); }
    hasAttribute(name) { return this.attrs.has(name); }
    remove() {
      if (this.parentElement) {
        const idx = this.parentElement.children.indexOf(this);
        if (idx >= 0) this.parentElement.children.splice(idx, 1);
        this.parentElement = null;
      }
      this.isConnected = false;
    }
    focus() { activeElement = this; }
    showModal() { this.open = true; }
    close() {
      if (this.open) {
        this.open = false;
        this.onclose?.();
      }
    }
    addEventListener() {}
    contains(node) {
      let cur = node;
      while (cur) {
        if (cur === this) return true;
        cur = cur.parentElement;
      }
      return false;
    }
    matches(selector) {
      return selector.split(',').map(s => s.trim()).some(part => matchSingle(this, part));
    }
    closest(selector) {
      let cur = this;
      while (cur) {
        if (cur.matches(selector)) return cur;
        cur = cur.parentElement;
      }
      return null;
    }
    querySelectorAll(selector) {
      const results = [];
      const parts = selector.split(',').map(s => s.trim());
      const walk = node => {
        for (const child of node.children) {
          if (parts.some(p => matchDescendant(child, p, this))) results.push(child);
          walk(child);
        }
      };
      walk(this);
      return results;
    }
    querySelector(selector) {
      return this.querySelectorAll(selector)[0] ?? null;
    }
  }

  function matchSingle(el, sel) {
    let rest = sel;
    const tagMatch = rest.match(/^[a-zA-Z0-9]+/);
    if (tagMatch) {
      if (el.tagName !== tagMatch[0].toUpperCase()) return false;
      rest = rest.slice(tagMatch[0].length);
    }
    while (rest.length) {
      if (rest[0] === '#') {
        const m = rest.match(/^#([a-zA-Z0-9_-]+)/);
        if (!m || el.id !== m[1]) return false;
        rest = rest.slice(m[0].length);
      } else if (rest[0] === '.') {
        const m = rest.match(/^\.([a-zA-Z0-9_-]+)/);
        if (!m || !el.className.split(/\s+/).includes(m[1])) return false;
        rest = rest.slice(m[0].length);
      } else if (rest[0] === '[') {
        const m = rest.match(/^\[([a-zA-Z0-9_-]+)(?:="([^"]*)"|=([^\]]*))?\]/);
        if (!m) return false;
        const val = m[2] ?? m[3];
        if (val === undefined) {
          if (!el.attrs.has(m[1])) return false;
        } else if (el.attrs.get(m[1]) !== val) {
          return false;
        }
        rest = rest.slice(m[0].length);
      } else {
        return false;
      }
    }
    return true;
  }

  function matchDescendant(el, sel, root) {
    const tokens = sel.split(/\s+/).filter(Boolean);
    if (!matchSingle(el, tokens.at(-1))) return false;
    let cur = el.parentElement;
    for (let i = tokens.length - 2; i >= 0; i--) {
      let found = false;
      while (cur && cur !== root.parentElement) {
        if (matchSingle(cur, tokens[i])) { found = true; cur = cur.parentElement; break; }
        cur = cur.parentElement;
      }
      if (!found) return false;
    }
    return true;
  }

  const voidTags = new Set(['input', 'img', 'br', 'hr', 'meta', 'link']);

  function parseHTMLInto(container, html) {
    const stack = [container];
    const tokenRe = /<(\/?)([a-zA-Z0-9]+)([^>]*)>|([^<]+)/g;
    let m;
    while ((m = tokenRe.exec(html))) {
      const top = stack.at(-1);
      if (m[4] !== undefined) {
        if (m[4]) top._text += m[4];
      } else if (m[1] === '/') {
        if (stack.length > 1) stack.pop();
      } else {
        const tag = m[2].toLowerCase();
        const el = new FakeElement(tag, parseAttrs(m[3] || ''), top);
        top.children.push(el);
        if (tag === 'option' && el.attrs.has('selected') && top.tagName === 'SELECT') {
          top.value = el.value;
        }
        if (!voidTags.has(tag) && !m[3].trim().endsWith('/')) {
          stack.push(el);
        }
      }
    }
  }

  const root = new FakeElement('div', new Map([['id', 'content']]));
  const doc = {
    get activeElement() { return activeElement; },
    body: root,
    querySelector: sel => root.querySelector(sel),
    querySelectorAll: sel => root.querySelectorAll(sel),
  };
  return { root, doc, getActiveElement: () => activeElement };
}

function withFakeEnv(fn) {
  return async () => {
    const { root, doc, getActiveElement } = createFakeDOM();
    const prevDocument = globalThis.document;
    const prevLocation = globalThis.location;
    const prevConfirm = globalThis.confirm;
    let assignedURL = null;
    globalThis.document = doc;
    globalThis.location = {
      origin: 'https://service.test',
      hash: '#sharing',
      assign(url) { assignedURL = url; },
    };
    globalThis.confirm = () => { throw new Error('window.confirm must not be called'); };
    try {
      await fn({ root, doc, getActiveElement, getAssignedURL: () => assignedURL });
    } finally {
      globalThis.document = prevDocument;
      globalThis.location = prevLocation;
      globalThis.confirm = prevConfirm;
    }
  };
}

function jsonResponse(data) {
  return { json: async () => structuredClone(data) };
}

test('bulk calendar and Body toggles update DOM and policy locally with zero network requests', withFakeEnv(async ({ root }) => {
  const calls = [];
  let rerenders = 0;
  const request = async (url, opts = {}) => {
    calls.push({ url, method: opts.method || 'GET', body: opts.body ? JSON.parse(opts.body) : null });
    if (url === '/app/api/shares') return jsonResponse({ shares: [], emailEnabled: true });
    if (url === '/app/api/calendars') {
      return jsonResponse({
        accounts: [{
          sub: 'sub-1',
          email: 'noor@plan.example',
          calendars: [{ id: 'cal-a', title: 'Work' }, { id: 'cal-b', title: 'Personal' }],
        }],
      });
    }
    if (url === '/app/api/session') return jsonResponse({ shares: [] });
    throw new Error(`Unexpected request: ${url}`);
  };
  const notices = [];
  const controls = sharingControls({
    request,
    escape: esc,
    notice: (msg, err) => notices.push({ msg, err }),
    rerender: async () => { rerenders++; },
  });

  root.innerHTML = await controls.render('new');
  controls.mounted();
  assert.equal(calls.length, 3);
  calls.length = 0;

  const bulkDetails = root.querySelector('[data-share-bulk="details"]');
  await controls.click(bulkDetails);
  assert.equal(calls.length, 0);
  assert.equal(rerenders, 0);
  const selects = root.querySelectorAll('select[data-share-calendar]');
  assert.equal(selects.length, 2);
  assert.deepEqual(selects.map(s => s.value), ['details', 'details']);
  assert.match(root.querySelector('#share-scope-summary').textContent, /2 full calendars/);

  const bulkBusy = root.querySelector('[data-share-bulk="busy"]');
  await controls.click(bulkBusy);
  assert.equal(calls.length, 0);
  assert.deepEqual(selects.map(s => s.value), ['busy', 'busy']);
  assert.match(root.querySelector('#share-scope-summary').textContent, /2 busy-only calendars/);

  const bodyAll = root.querySelector('[data-share-body="all"]');
  await controls.click(bodyAll);
  assert.equal(calls.length, 0);
  assert.equal(rerenders, 0);
  for (const k of ['workouts', 'health', 'nutrition', 'taken']) {
    assert.equal(root.querySelector(`input[data-share-section="${k}"]`).checked, true);
  }
  assert.match(root.querySelector('#share-scope-summary').textContent, /Workouts · Health trends · Food · Taken/);

  const bodyNone = root.querySelector('[data-share-body="none"]');
  await controls.click(bodyNone);
  assert.equal(calls.length, 0);
  for (const k of ['workouts', 'health', 'nutrition', 'taken']) {
    assert.equal(root.querySelector(`input[data-share-section="${k}"]`).checked, false);
  }
}));

test('preview dialog saves draft, posts preview, loads preview account, and completes Send invitation in place', withFakeEnv(async ({ root, getAssignedURL }) => {
  const calls = [];
  let rerenders = 0;
  const notices = [];
  const savedPolicy = { calendars: [], sections: { personalPlan: false, workouts: true, health: false, nutrition: true, taken: false, notes: false, listening: false }, expiresOn: '2027-01-15', allowFeeds: true };
  const request = async (url, opts = {}) => {
    const body = opts.body ? JSON.parse(opts.body) : null;
    calls.push({ url, method: opts.method || 'GET', body });
    if (url === '/app/api/shares' && (opts.method || 'GET') === 'GET') return jsonResponse({ shares: [], emailEnabled: true });
    if (url === '/app/api/calendars') return jsonResponse({ accounts: [] });
    if (url === '/app/api/session') return jsonResponse({ shares: [] });
    if (url === '/app/api/shares' && opts.method === 'POST') {
      return jsonResponse({ id: 'share-1', email: body.email, status: 'draft', version: 1, publishedVersion: null, draftPolicy: body.policy, previewed: false });
    }
    if (url === '/app/api/shares/share-1/preview' && opts.method === 'POST') {
      return jsonResponse({ url: 'https://service.test/share/share-1?preview=1' });
    }
    if (url === '/app/api/shared/share-1/account?preview=1') {
      return jsonResponse({
        audience: 'coach@plan.example',
        preview: true,
        canPublish: false,
        expiresOn: '2027-01-15',
        views: ['overview', 'workouts', 'nutrition'],
        dataFeedsAllowed: true,
        feedAccess: { sections: ['workouts', 'nutrition'], calendars: { busy: 0, details: 0 } },
      });
    }
    if (url === '/app/api/shares/share-1/send' && opts.method === 'POST') {
      return jsonResponse({ id: 'share-1', email: 'coach@plan.example', status: 'invited', version: 1, publishedVersion: 1, policy: savedPolicy, draftPolicy: savedPolicy, previewed: true });
    }
    throw new Error(`Unexpected request: ${opts.method || 'GET'} ${url}`);
  };
  const controls = sharingControls({
    request,
    escape: esc,
    notice: (msg, err) => notices.push({ msg, err }),
    rerender: async () => { rerenders++; },
  });

  root.innerHTML = await controls.render('new');
  controls.mounted();
  const emailInput = root.querySelector('#share-email');
  emailInput.value = 'coach@plan.example';
  controls.change(emailInput);
  const workoutsBox = root.querySelector('input[data-share-section="workouts"]');
  workoutsBox.checked = true;
  controls.change(workoutsBox);

  calls.length = 0;
  await controls.click(root.querySelector('[data-share-action="preview"]'));
  assert.equal(getAssignedURL(), null);
  assert.deepEqual(calls.map(c => `${c.method} ${c.url}`), [
    'POST /app/api/shares',
    'POST /app/api/shares/share-1/preview',
    'GET /app/api/shared/share-1/account?preview=1',
  ]);
  const dialog = root.querySelector('#share-preview-dialog');
  assert.equal(dialog.open, true);
  assert.match(dialog.textContent, /coach@plan\.example/);
  assert.match(dialog.textContent, /Workouts, Food/);
  assert.match(dialog.textContent, /Through 2027-01-15 \(UTC\)/);
  assert.match(dialog.textContent, /Workouts · Food/);
  assert.equal(dialog.querySelector('a[href="https://service.test/share/share-1?preview=1"]') !== null, true);

  await controls.click(dialog.querySelector('[data-share-dialog-publish="send"]'));
  assert.equal(dialog.open, false);
  assert.equal(rerenders, 1);
  assert.equal(calls.at(-1).url, '/app/api/shares/share-1/send');
  assert.match(notices.at(-1).msg, /Invitation sent/);
}));

test('preview dialog completes Save access in place for an existing published share', withFakeEnv(async ({ root, getAssignedURL }) => {
  const calls = [];
  let rerenders = 0;
  const basePolicy = { calendars: [], sections: { personalPlan: false, workouts: true, health: false, nutrition: false, taken: false, notes: false, listening: false } };
  const existing = { id: 'share-2', email: 'coach@plan.example', status: 'active', version: 1, publishedVersion: 1, policy: basePolicy, draftPolicy: basePolicy, previewed: false };
  const request = async (url, opts = {}) => {
    const body = opts.body ? JSON.parse(opts.body) : null;
    calls.push({ url, method: opts.method || 'GET', body });
    if (url === '/app/api/shares') return jsonResponse({ shares: [existing], emailEnabled: true });
    if (url === '/app/api/calendars') return jsonResponse({ accounts: [] });
    if (url === '/app/api/session') return jsonResponse({ shares: [] });
    if (url === '/app/api/shares/share-2/draft' && opts.method === 'PUT') {
      return jsonResponse({ ...existing, version: 2, draftPolicy: body.policy, previewed: false });
    }
    if (url === '/app/api/shares/share-2/preview' && opts.method === 'POST') {
      return jsonResponse({ url: 'https://service.test/share/share-2?preview=2' });
    }
    if (url === '/app/api/shared/share-2/account?preview=2') {
      return jsonResponse({ audience: 'coach@plan.example', preview: true, canPublish: true, expiresOn: null, views: ['overview', 'workouts', 'nutrition'], dataFeedsAllowed: false });
    }
    if (url === '/app/api/shares/share-2/publish' && opts.method === 'POST') {
      return jsonResponse({ ...existing, version: 2, publishedVersion: 2, policy: body, draftPolicy: basePolicy, previewed: true });
    }
    throw new Error(`Unexpected request: ${opts.method || 'GET'} ${url}`);
  };
  const controls = sharingControls({ request, escape: esc, notice: () => {}, rerender: async () => { rerenders++; } });

  root.innerHTML = await controls.render('share-2');
  controls.mounted();
  const foodBox = root.querySelector('input[data-share-section="nutrition"]');
  foodBox.checked = true;
  controls.change(foodBox);

  calls.length = 0;
  await controls.click(root.querySelector('[data-share-publish="publish"]'));
  assert.equal(getAssignedURL(), null);
  const dialog = root.querySelector('#share-preview-dialog');
  assert.equal(dialog.open, true);
  assert.ok(dialog.querySelector('[data-share-dialog-publish="publish"]'));
  assert.ok(dialog.querySelector('[data-share-dialog-publish="send"]'));

  await controls.click(dialog.querySelector('[data-share-dialog-publish="publish"]'));
  assert.equal(dialog.open, false);
  assert.equal(rerenders, 1);
  assert.equal(calls.at(-1).url, '/app/api/shares/share-2/publish');
}));

test('guest revocation requires inline row confirmation with focus management and Escape cancel', withFakeEnv(async ({ root, getActiveElement }) => {
  const calls = [];
  let rerenders = 0;
  const basePolicy = { calendars: [], sections: { personalPlan: false, workouts: true, health: false, nutrition: false, taken: false, notes: false, listening: false } };
  const guest = { id: 'share-9', email: 'guest@plan.example', guestName: 'Noor Guest', status: 'active', version: 1, publishedVersion: 1, policy: basePolicy, draftPolicy: basePolicy, previewed: true };
  const request = async (url, opts = {}) => {
    calls.push({ url, method: opts.method || 'GET' });
    if (url === '/app/api/shares') return jsonResponse({ shares: [guest], emailEnabled: true });
    if (url === '/app/api/calendars') return jsonResponse({ accounts: [] });
    if (url === '/app/api/session') return jsonResponse({ shares: [] });
    if (url === '/app/api/shares/share-9/revoke' && opts.method === 'POST') return jsonResponse({ ...guest, status: 'revoked' });
    throw new Error(`Unexpected request: ${url}`);
  };
  const controls = sharingControls({ request, escape: esc, notice: () => {}, rerender: async () => { rerenders++; } });

  root.innerHTML = await controls.render('');
  controls.mounted();
  calls.length = 0;

  const trigger = root.querySelector('[data-share-revoke="share-9"]');
  await controls.click(trigger);
  assert.equal(calls.length, 0);
  assert.equal(trigger.getAttribute('aria-expanded'), 'true');
  const cancelBtn = root.querySelector('[data-confirm-cancel="share-9"]');
  assert.ok(cancelBtn);
  assert.equal(getActiveElement(), cancelBtn);

  let prevented = false;
  assert.equal(controls.keydown({ key: 'Escape', preventDefault() { prevented = true; } }), true);
  assert.equal(prevented, true);
  assert.equal(root.querySelector('[data-confirm-bar]'), null);
  assert.equal(trigger.getAttribute('aria-expanded'), 'false');
  assert.equal(getActiveElement(), trigger);
  assert.equal(calls.length, 0);

  await controls.click(trigger);
  await controls.click(root.querySelector('[data-confirm-cancel="share-9"]'));
  assert.equal(root.querySelector('[data-confirm-bar]'), null);
  assert.equal(getActiveElement(), trigger);

  await controls.click(trigger);
  await controls.click(root.querySelector('[data-confirm-accept="share-9"]'));
  assert.deepEqual(calls, [{ url: '/app/api/shares/share-9/revoke', method: 'POST' }]);
  assert.equal(rerenders, 1);
}));

test('feed revoke and delete use inline row confirmation with zero window.confirm calls', withFakeEnv(async ({ root, getActiveElement }) => {
  const calls = [];
  const notices = [];
  let feedsList = [
    { id: 'feed-active', name: 'Active feed', createdAt: 1700000000000, revokedAt: null },
    { id: 'feed-revoked', name: 'Old feed', createdAt: 1700000000000, revokedAt: 1700001000000 },
  ];
  const request = async (url, opts = {}) => {
    const method = opts.method || 'GET';
    calls.push({ url, method });
    if (url === '/app/api/feeds' && method === 'GET') return jsonResponse({ feeds: feedsList });
    if (url === '/app/api/feeds/feed-active/revoke' && method === 'POST') {
      feedsList = feedsList.map(f => f.id === 'feed-active' ? { ...f, revokedAt: 1700002000000 } : f);
      return jsonResponse({ ok: true });
    }
    if (url === '/app/api/feeds/feed-revoked' && method === 'DELETE') {
      feedsList = feedsList.filter(f => f.id !== 'feed-revoked');
      return jsonResponse({ ok: true });
    }
    throw new Error(`Unexpected request: ${method} ${url}`);
  };

  const controller = shareFeedControls({ request, escape: esc, notice: (msg, err) => notices.push({ msg, err }) });
  await controller.mount(root, '/app/api/feeds');
  calls.length = 0;

  await root.onclick({ target: root.querySelector('[data-feed-revoke="feed-active"]') });
  assert.equal(calls.length, 0);
  assert.equal(getActiveElement(), root.querySelector('[data-confirm-cancel="feed-active"]'));

  let prevented = false;
  root.onkeydown({ key: 'Escape', preventDefault() { prevented = true; } });
  assert.equal(prevented, true);
  assert.equal(root.querySelector('[data-confirm-bar]'), null);
  assert.equal(getActiveElement(), root.querySelector('[data-feed-revoke="feed-active"]'));

  await root.onclick({ target: root.querySelector('[data-feed-revoke="feed-active"]') });
  await root.onclick({ target: root.querySelector('[data-confirm-accept="feed-active"]') });
  assert.equal(calls[0].method, 'POST');
  assert.equal(calls[0].url, '/app/api/feeds/feed-active/revoke');

  calls.length = 0;
  await root.onclick({ target: root.querySelector('[data-feed-delete="feed-revoked"]') });
  assert.equal(calls.length, 0);
  assert.equal(getActiveElement(), root.querySelector('[data-confirm-cancel="feed-revoked"]'));

  await root.onclick({ target: root.querySelector('[data-confirm-cancel="feed-revoked"]') });
  assert.equal(root.querySelector('[data-confirm-bar]'), null);
  assert.equal(getActiveElement(), root.querySelector('[data-feed-delete="feed-revoked"]'));

  await root.onclick({ target: root.querySelector('[data-feed-delete="feed-revoked"]') });
  await root.onclick({ target: root.querySelector('[data-confirm-accept="feed-revoked"]') });
  assert.equal(calls[0].method, 'DELETE');
  assert.equal(calls[0].url, '/app/api/feeds/feed-revoked');
  assert.match(notices.at(-1).msg, /Revoked connection deleted/);
}));

test('app.css unifies feed-page typography, 4px radii, and button hierarchy', () => {
  const css = readFileSync(new URL('../public/app/assets/app.css', import.meta.url), 'utf8');
  assert.doesNotMatch(css, /\.feed-page\{[^}]*-apple-system/);
  assert.doesNotMatch(css, /\.feed-page\s+\.button\{/);
  assert.doesNotMatch(css, /\.feed-api-credentials\s+\.button\{/);
  assert.doesNotMatch(css, /border-radius:\s*7px/);
  assert.match(css, /\.row-confirm\{/);
  assert.match(css, /\.notice:empty,\.login-error:empty,\.loading:empty\{/);
  assert.match(css, /select:focus-visible/);
  assert.match(css, /\[tabindex="0"\]:focus-visible/);
  assert.doesNotMatch(css, /\.filter-chip\{[^}]*overflow:\s*hidden/);
  assert.match(css, /\.calendar-shell\{[^}]*scroll-padding-top:/);
});

test('opening preview dialog disarms armed revoke bar and Escape does not block modal dismissal', withFakeEnv(async ({ root, getActiveElement }) => {
  const basePolicy = { calendars: [], sections: { personalPlan: false, workouts: true, health: false, nutrition: false, taken: false, notes: false, listening: false } };
  const guest = { id: 'share-10', email: 'guest@plan.example', guestName: 'Noor Guest', status: 'active', version: 1, publishedVersion: 1, policy: basePolicy, draftPolicy: basePolicy, previewed: false };
  const request = async (url, opts = {}) => {
    const body = opts.body ? JSON.parse(opts.body) : null;
    if (url === '/app/api/shares' && (opts.method || 'GET') === 'GET') return jsonResponse({ shares: [guest], emailEnabled: true });
    if (url === '/app/api/calendars') return jsonResponse({ accounts: [] });
    if (url === '/app/api/session') return jsonResponse({ shares: [] });
    if (url === '/app/api/shares/share-10/draft' && opts.method === 'PUT') return jsonResponse({ ...guest, version: 2, draftPolicy: body.policy, previewed: false });
    if (url === '/app/api/shares/share-10/preview' && opts.method === 'POST') return jsonResponse({ url: 'https://service.test/share/share-10?preview=1' });
    if (url === '/app/api/shared/share-10/account?preview=1') return jsonResponse({ audience: 'guest@plan.example', preview: true, canPublish: true, expiresOn: null, views: ['overview', 'workouts'], dataFeedsAllowed: false });
    throw new Error(`Unexpected request: ${opts.method || 'GET'} ${url}`);
  };
  const controls = sharingControls({ request, escape: esc, notice: () => {}, rerender: async () => {} });
  root.innerHTML = await controls.render('share-10');
  controls.mounted();

  await controls.click(root.querySelector('[data-share-revoke="share-10"]'));
  assert.ok(root.querySelector('[data-confirm-bar]'));

  const previewBtn = root.querySelector('[data-share-action="preview"]');
  await controls.click(previewBtn);
  assert.equal(root.querySelector('[data-confirm-bar]'), null);
  const dialog = root.querySelector('#share-preview-dialog');
  assert.equal(dialog.open, true);

  let prevented = false;
  assert.equal(controls.keydown({ key: 'Escape', preventDefault() { prevented = true; } }), false);
  assert.equal(prevented, false);

  dialog.close();
  assert.equal(getActiveElement(), previewBtn);
}));

test('confirming revoke-share moves focus to the next guest row action or guests heading', withFakeEnv(async ({ root, getActiveElement }) => {
  const basePolicy = { calendars: [], sections: { personalPlan: false, workouts: true, health: false, nutrition: false, taken: false, notes: false, listening: false } };
  let shares = [
    { id: 'share-a', email: 'a@plan.example', status: 'active', version: 1, publishedVersion: 1, policy: basePolicy, draftPolicy: basePolicy, previewed: true },
    { id: 'share-b', email: 'b@plan.example', status: 'active', version: 1, publishedVersion: 1, policy: basePolicy, draftPolicy: basePolicy, previewed: true },
  ];
  const request = async (url, opts = {}) => {
    if (url === '/app/api/shares') return jsonResponse({ shares, emailEnabled: true });
    if (url === '/app/api/calendars') return jsonResponse({ accounts: [] });
    if (url === '/app/api/session') return jsonResponse({ shares: [] });
    if (url === '/app/api/shares/share-a/revoke' && opts.method === 'POST') {
      shares = shares.filter(s => s.id !== 'share-a');
      return jsonResponse({ ok: true });
    }
    if (url === '/app/api/shares/share-b/revoke' && opts.method === 'POST') {
      shares = shares.filter(s => s.id !== 'share-b');
      return jsonResponse({ ok: true });
    }
    throw new Error(`Unexpected request: ${url}`);
  };
  let controls;
  controls = sharingControls({
    request,
    escape: esc,
    notice: () => {},
    rerender: async () => {
      root.innerHTML = await controls.render('');
      controls.mounted();
    },
  });

  root.innerHTML = await controls.render('');
  controls.mounted();

  await controls.click(root.querySelector('[data-share-revoke="share-a"]'));
  await controls.click(root.querySelector('[data-confirm-accept="share-a"]'));
  assert.ok(root.querySelector('[data-share-row="share-b"]').contains(getActiveElement()));

  await controls.click(root.querySelector('[data-share-revoke="share-b"]'));
  await controls.click(root.querySelector('[data-confirm-accept="share-b"]'));
  assert.equal(getActiveElement(), root.querySelector('#share-guests-heading'));
  assert.equal(root.querySelector('#share-guests-heading').getAttribute('tabindex'), '-1');
}));

test('feed revoke and delete move focus to same-row delete, next row, or Manage feeds summary, and draw preserves focus on any control', withFakeEnv(async ({ root, getActiveElement }) => {
  let feedsList = [
    { id: 'feed-1', name: 'First feed', createdAt: 1700000000000, revokedAt: null },
    { id: 'feed-2', name: 'Second feed', createdAt: 1700000000000, revokedAt: 1700001000000 },
  ];
  const request = async (url, opts = {}) => {
    const method = opts.method || 'GET';
    if (url === '/app/api/feeds' && method === 'GET') return jsonResponse({ feeds: feedsList });
    if (url === '/app/api/feeds/feed-1/revoke' && method === 'POST') {
      feedsList = feedsList.map(f => f.id === 'feed-1' ? { ...f, revokedAt: 1700002000000 } : f);
      return jsonResponse({ ok: true });
    }
    if (url === '/app/api/feeds/feed-1' && method === 'DELETE') {
      feedsList = feedsList.filter(f => f.id !== 'feed-1');
      return jsonResponse({ ok: true });
    }
    if (url === '/app/api/feeds/feed-2' && method === 'DELETE') {
      feedsList = feedsList.filter(f => f.id !== 'feed-2');
      return jsonResponse({ ok: true });
    }
    throw new Error(`Unexpected request: ${method} ${url}`);
  };
  const controller = shareFeedControls({ request, escape: esc, notice: () => {} });
  await controller.mount(root, '/app/api/feeds');

  const manageSummary = root.querySelector('details[data-feed-panel="manage"] summary');
  manageSummary.focus();
  await root.onclick({ target: root.querySelector('[data-feed-revoke="feed-1"]') });
  await root.onclick({ target: root.querySelector('[data-confirm-accept="feed-1"]') });
  assert.equal(getActiveElement(), root.querySelector('[data-feed-delete="feed-1"]'));

  await root.onclick({ target: root.querySelector('[data-feed-delete="feed-1"]') });
  await root.onclick({ target: root.querySelector('[data-confirm-accept="feed-1"]') });
  assert.equal(getActiveElement(), root.querySelector('[data-feed-delete="feed-2"]'));

  await root.onclick({ target: root.querySelector('[data-feed-delete="feed-2"]') });
  await root.onclick({ target: root.querySelector('[data-confirm-accept="feed-2"]') });
  assert.equal(getActiveElement(), root.querySelector('[data-feed-form] button'));
}));

test('sharing.click ignores feed confirmation buttons so feed actions do not trigger a full sharing rerender', withFakeEnv(async ({ root }) => {
  let rerenders = 0;
  const request = async url => {
    if (url === '/app/api/shares') return jsonResponse({ shares: [], emailEnabled: true });
    if (url === '/app/api/calendars') return jsonResponse({ accounts: [] });
    if (url === '/app/api/session') return jsonResponse({ shares: [] });
    throw new Error(`Unexpected request: ${url}`);
  };
  const controls = sharingControls({ request, escape: esc, notice: () => {}, rerender: async () => { rerenders++; } });
  root.innerHTML = await controls.render('personal');
  root.querySelector('#share-feed-controls').innerHTML = `<button data-confirm-accept="feed-1" data-confirm-action="revoke-feed">Revoke feed</button><button data-confirm-cancel="feed-1" data-confirm-action="revoke-feed">Cancel</button>`;

  assert.equal(await controls.click(root.querySelector('[data-confirm-accept="feed-1"]')), false);
  assert.equal(await controls.click(root.querySelector('[data-confirm-cancel="feed-1"]')), false);
  assert.equal(rerenders, 0);
}));

test('preview dialog keeps #share-preview-error mounted without hidden, skips inert notice(), and re-injects repeated identical errors', withFakeEnv(async ({ root }) => {
  const notices = [];
  const basePolicy = { calendars: [], sections: { personalPlan: false, workouts: true, health: false, nutrition: false, taken: false, notes: false, listening: false } };
  const request = async (url, opts = {}) => {
    const body = opts.body ? JSON.parse(opts.body) : null;
    if (url === '/app/api/shares' && (opts.method || 'GET') === 'GET') return jsonResponse({ shares: [], emailEnabled: true });
    if (url === '/app/api/calendars') return jsonResponse({ accounts: [] });
    if (url === '/app/api/session') return jsonResponse({ shares: [] });
    if (url === '/app/api/shares' && opts.method === 'POST') {
      return jsonResponse({ id: 'share-err', email: body.email, status: 'draft', version: 1, publishedVersion: null, draftPolicy: body.policy, previewed: false });
    }
    if (url === '/app/api/shares/share-err/preview' && opts.method === 'POST') {
      return jsonResponse({ url: 'https://service.test/share/share-err?preview=1' });
    }
    if (url === '/app/api/shared/share-err/account?preview=1') {
      return jsonResponse({ audience: 'coach@plan.example', preview: true, canPublish: false, expiresOn: null, views: ['overview', 'workouts'], dataFeedsAllowed: false });
    }
    if (url === '/app/api/shares/share-err/send' && opts.method === 'POST') {
      throw new Error('Could not send invitation.');
    }
    throw new Error(`Unexpected request: ${opts.method || 'GET'} ${url}`);
  };
  const controls = sharingControls({ request, escape: esc, notice: (msg, err) => notices.push({ msg, err }), rerender: async () => {} });

  root.innerHTML = await controls.render('new');
  controls.mounted();

  const dialogError = root.querySelector('#share-preview-dialog #share-preview-error');
  assert.ok(dialogError);
  assert.equal(dialogError.getAttribute('role'), 'alert');
  assert.equal(dialogError.hasAttribute('hidden'), false);
  assert.equal(dialogError.hidden, false);

  const emailInput = root.querySelector('#share-email');
  emailInput.value = 'coach@plan.example';
  controls.change(emailInput);
  const workoutsBox = root.querySelector('input[data-share-section="workouts"]');
  workoutsBox.checked = true;
  controls.change(workoutsBox);

  await controls.click(root.querySelector('[data-share-action="preview"]'));
  const sendBtn = root.querySelector('#share-preview-dialog [data-share-dialog-publish="send"]');
  await controls.click(sendBtn);
  assert.equal(dialogError.textContent, 'Could not send invitation.');
  assert.equal(dialogError.hidden, false);
  assert.equal(notices.length, 0);

  await controls.click(sendBtn);
  assert.equal(dialogError.textContent, '');
  assert.equal(notices.length, 0);
  await new Promise(resolve => setTimeout(resolve, 40));
  assert.equal(dialogError.textContent, 'Could not send invitation.');
}));

test('row confirmation links consequence warning via aria-describedby on group and buttons', withFakeEnv(async ({ root, getActiveElement }) => {
  const basePolicy = { calendars: [], sections: { personalPlan: false, workouts: true, health: false, nutrition: false, taken: false, notes: false, listening: false } };
  const guest = { id: 'share-desc', email: 'guest@plan.example', guestName: 'Noor Guest', status: 'active', version: 1, publishedVersion: 1, policy: basePolicy, draftPolicy: basePolicy, previewed: true };
  const request = async url => {
    if (url === '/app/api/shares') return jsonResponse({ shares: [guest], emailEnabled: true });
    if (url === '/app/api/calendars') return jsonResponse({ accounts: [] });
    if (url === '/app/api/session') return jsonResponse({ shares: [] });
    throw new Error(`Unexpected request: ${url}`);
  };
  const controls = sharingControls({ request, escape: esc, notice: () => {}, rerender: async () => {} });
  root.innerHTML = await controls.render('');
  controls.mounted();

  await controls.click(root.querySelector('[data-share-revoke="share-desc"]'));
  const bar = root.querySelector('[data-confirm-bar="revoke-share:share-desc"]');
  const msg = bar.querySelector('p');
  const cancelBtn = bar.querySelector('[data-confirm-cancel="share-desc"]');
  const acceptBtn = bar.querySelector('[data-confirm-accept="share-desc"]');
  assert.ok(msg.id);
  assert.equal(bar.getAttribute('aria-describedby'), msg.id);
  assert.equal(cancelBtn.getAttribute('aria-describedby'), msg.id);
  assert.equal(acceptBtn.getAttribute('aria-describedby'), msg.id);
  assert.equal(getActiveElement(), cancelBtn);
}));

test('shareFeedControls uses sequential headings for #feeds and #sharing and updates persistent response status in place', withFakeEnv(async ({ root }) => {
  const request = async url => {
    if (url === '/app/api/feeds') return jsonResponse({ feeds: [] });
    throw new Error(`Unexpected request: ${url}`);
  };
  const controller = shareFeedControls({ request, escape: esc, notice: () => {} });

  await controller.mount(root, '/app/api/shared/s1/feeds', {
    preview: true,
    previewManifest: { scope: 'share', access: { sections: ['workouts'], calendars: { busy: 0, details: 0 } }, types: [{ type: 'health.workout' }], calendar: null },
    previewVersion: '1',
    heading: false,
    baseHeadingLevel: 2,
  });
  await root.onsubmit({ target: root.querySelector('[data-feed-form]'), preventDefault() {} });
  const statusEl = root.querySelector('[data-response-status]');
  assert.ok(statusEl);
  assert.equal(statusEl.getAttribute('role'), 'status');
  assert.equal(statusEl.textContent, '');
  const feedsHeadings = root.querySelectorAll('h1,h2,h3,h4,h5,h6').map(h => h.tagName);
  assert.deepEqual(feedsHeadings, ['H2', 'H2']);

  await controller.mount(root, '/app/api/feeds', {
    preview: true,
    previewManifest: { scope: 'share', access: { sections: ['workouts'], calendars: { busy: 0, details: 0 } }, types: [{ type: 'health.workout' }], calendar: null },
    previewVersion: '1',
    heading: true,
    baseHeadingLevel: 3,
  });
  await root.onsubmit({ target: root.querySelector('[data-feed-form]'), preventDefault() {} });
  const sharingHeadings = root.querySelectorAll('h1,h2,h3,h4,h5,h6').map(h => h.tagName);
  assert.deepEqual(sharingHeadings, ['H3', 'H4', 'H4']);
}));

test('guest calendar permissions stay account-specific, including identical IDs and names', withFakeEnv(async ({ root }) => {
  const accounts = [
    { sub:'one', email:'noor@plan.example', calendars:[{ id:'shared', title:'Studio' }, { id:'other', title:'Studio' }] },
    { sub:'two', email:'noor+team@plan.example', calendars:[{ id:'shared', title:'Studio' }] },
  ];
  const request = async url => {
    if (url === '/app/api/shares') return jsonResponse({ shares:[], emailEnabled:true });
    if (url === '/app/api/calendars') return jsonResponse({ accounts, ready:true });
    if (url === '/app/api/session') return jsonResponse({ shares:[] });
    throw new Error(`Unexpected request: ${url}`);
  };
  const controls = sharingControls({ request, escape:esc, notice:assert.fail, rerender:assert.fail });
  root.innerHTML = await controls.render('new');
  controls.mounted();
  assert.equal(root.querySelector('[data-share-action="new"]'), null);
  const selects = root.querySelectorAll('select[data-share-calendar]');
  assert.deepEqual(selects.map(s => s.getAttribute('aria-label')), [
    'Studio, shared, noor@plan.example access',
    'Studio, other, noor@plan.example access',
    'Studio, noor+team@plan.example access',
  ]);
  const bulk = root.querySelector('[data-share-bulk="busy"][data-share-sub="one"]');
  assert.match(bulk.getAttribute('aria-label'), /noor@plan.example/);
  await controls.click(bulk);
  assert.deepEqual(selects.map(s => s.value), ['busy', 'busy', 'none']);
  root.innerHTML = await controls.render('personal');
  assert.equal(root.querySelector('a[href="#sharing/personal"]'), null);
  assert.ok(root.querySelector('a[href="#sharing"]'));
}));
