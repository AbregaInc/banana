import test from 'node:test';
import assert from 'node:assert/strict';
import { calendarSettingsHTML } from '../public/app/assets/calendar-settings.js';
import { captureFocus, elementSelectors, isDialogOpen, restoreFocus } from '../public/app/assets/focus-coordinator.js';
import { confirmFallbackSelectors, focusAfterConfirm } from '../public/app/assets/row-confirm.js';

function parseAttrs(raw) {
  const attrs = new Map();
  const re = /([a-zA-Z0-9_-]+)(?:="([^"]*)"|='([^']*)')?/g;
  let m;
  while ((m = re.exec(raw))) attrs.set(m[1], m[2] ?? m[3] ?? '');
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
      this.hidden = this.attrs.has('hidden');
      this.open = this.attrs.has('open');
      this.type = this.attrs.get('type') ?? '';
      this.value = this.attrs.get('value') ?? '';
      this.selectionStart = 0;
      this.selectionEnd = 0;
      this.dataset = new Proxy({}, {
        get: (_, prop) => {
          const attr = 'data-' + String(prop).replace(/[A-Z]/g, c => '-' + c.toLowerCase());
          return this.attrs.has(attr) ? this.attrs.get(attr) : undefined;
        },
      });
    }
    get id() { return this.attrs.get('id') ?? ''; }
    get className() { return this.attrs.get('class') ?? ''; }
    get innerHTML() { return this._html ?? ''; }
    set innerHTML(html) {
      this._html = String(html);
      this.children = [];
      this._text = '';
      parseHTMLInto(this, this._html);
    }
    getAttribute(name) { return this.attrs.has(name) ? this.attrs.get(name) : null; }
    setAttribute(name, val) { this.attrs.set(name, String(val)); }
    hasAttribute(name) { return this.attrs.has(name); }
    focus() { activeElement = this; }
    setSelectionRange(start, end) { this.selectionStart = start; this.selectionEnd = end; }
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
    const tokens = sel.match(/(?:[^\s"']+|"[^"]*"|'[^']*')+/g) ?? [];
    if (!tokens.length || !matchSingle(el, tokens.at(-1))) return false;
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

  const voidTags = new Set(['input', 'img', 'br', 'hr']);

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
        if (!voidTags.has(tag) && !m[3].trim().endsWith('/')) stack.push(el);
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

function withFakeDOM(fn) {
  return () => {
    const env = createFakeDOM();
    const prevDocument = globalThis.document;
    globalThis.document = env.doc;
    try {
      fn(env);
    } finally {
      globalThis.document = prevDocument;
    }
  };
}

test('captureFocus and restoreFocus preserve focus across DOM replacement including changing data-plan-day and data-notes-page', withFakeDOM(({ root, getActiveElement }) => {
  root.innerHTML = `<div class="period-controls"><button data-plan-day="2026-12-21" aria-label="Previous day">←</button><button data-plan-day="2026-12-22">Today</button><button data-plan-day="2026-12-23" aria-label="Next day">→</button></div>`;
  root.querySelector('[aria-label="Previous day"]').focus();
  const snap = captureFocus(root);
  root.innerHTML = `<div class="period-controls"><button data-plan-day="2026-12-20" aria-label="Previous day">←</button><button data-plan-day="2026-12-22">Today</button><button data-plan-day="2026-12-22" aria-label="Next day">→</button></div>`;
  const restored = restoreFocus(root, snap);
  assert.equal(restored, root.querySelector('[aria-label="Previous day"]'));
  assert.equal(getActiveElement(), restored);

  root.innerHTML = `<nav><button data-notes-page="-1">Previous</button><button data-notes-page="1">Next</button></nav>`;
  root.querySelector('[data-notes-page="1"]').focus();
  const notesSnap = captureFocus(root);
  root.innerHTML = `<nav><button data-notes-page="-1">Previous</button></nav>`;
  const restoredNotes = restoreFocus(root, notesSnap);
  assert.equal(restoredNotes, root.querySelector('[data-notes-page="-1"]'));
}));

test('captureFocus preserves text selection and restoreFocus skips open dialogs outside root', withFakeDOM(({ root, doc, getActiveElement }) => {
  root.innerHTML = `<input id="share-email" type="text" value="noor@plan.example"><dialog id="detail"></dialog>`;
  const input = root.querySelector('#share-email');
  input.focus();
  input.setSelectionRange(2, 6);
  const snap = captureFocus(root);
  root.innerHTML = `<input id="share-email" type="text" value="noor@plan.example"><dialog id="detail"></dialog>`;
  const restored = restoreFocus(root, snap);
  assert.equal(restored, root.querySelector('#share-email'));
  assert.equal(restored.selectionStart, 2);
  assert.equal(restored.selectionEnd, 6);

  const dialog = root.querySelector('#detail');
  dialog.open = true;
  assert.equal(isDialogOpen(doc), true);
  assert.equal(restoreFocus(root, snap), null);
  assert.equal(getActiveElement(), restored);
}));

test('elementSelectors distinguishes multi-attribute calendar checkboxes and details summaries', withFakeDOM(({ root }) => {
  root.innerHTML = `<input type="checkbox" data-calendar-choice="notifications" data-calendar-id="cal-1"><details data-feed-panel="manage"><summary>Manage feeds</summary></details>`;
  const cb = root.querySelector('[data-calendar-choice="notifications"]');
  assert.ok(elementSelectors(cb, root).includes('input[data-calendar-choice="notifications"][data-calendar-id="cal-1"]'));
  const summary = root.querySelector('summary');
  assert.ok(elementSelectors(summary, root).includes('details[data-feed-panel="manage"] summary'));
}));

test('confirmFallbackSelectors and focusAfterConfirm move focus to same-row action, neighbor row, or heading', withFakeDOM(({ root, getActiveElement }) => {
  root.innerHTML = `<h2 id="list-heading">Items</h2><div data-item-row="a"><button data-act="a">A</button></div><div data-item-row="b"><button data-act="b">B</button></div>`;
  const selectors = confirmFallbackSelectors(root, {
    rowAttr: 'data-item-row',
    id: 'a',
    rowActionSelector: 'button',
    fallbackSelectors: ['#list-heading'],
  });
  root.innerHTML = `<h2 id="list-heading">Items</h2><div data-item-row="b"><button data-act="b">B</button></div>`;
  const focused = focusAfterConfirm(root, selectors);
  assert.equal(focused, root.querySelector('[data-act="b"]'));
  assert.equal(getActiveElement(), focused);

  const lastSelectors = confirmFallbackSelectors(root, {
    rowAttr: 'data-item-row',
    id: 'b',
    rowActionSelector: 'button',
    fallbackSelectors: ['#list-heading'],
  });
  root.innerHTML = `<h2 id="list-heading">Items</h2>`;
  const heading = focusAfterConfirm(root, lastSelectors);
  assert.equal(heading, root.querySelector('#list-heading'));
  assert.equal(heading.getAttribute('tabindex'), '-1');
  assert.equal(getActiveElement(), heading);
}));

test('calendar focus follows the exact choice after regrouping and returns to search if it becomes disabled', withFakeDOM(({ root, getActiveElement }) => {
  const account = { email:'noor@plan.example', calendars:[{ id:'home', title:'Home', included:true, notifications:true }, { id:'work', title:'Work', included:true, notifications:true }] };
  const paint = accounts => { root.innerHTML = calendarSettingsHTML({ ready:true, accounts }, value => value); };
  paint([account]);
  const selector = '[data-calendar-choice="notifications"][data-calendar-id="work"]';
  root.querySelector(selector).focus();
  const snapshot = captureFocus(root, { fallbackSelectors:['#calendar-search'] });
  paint([account, { email:'noor+guest@plan.example', calendars:[account.calendars[1]] }]);
  restoreFocus(root, snapshot);
  assert.equal(getActiveElement(), root.querySelector(selector));
  account.calendars[1].included = false;
  paint([account]);
  restoreFocus(root, snapshot);
  assert.equal(getActiveElement(), root.querySelector('#calendar-search'));
}));
