export function cssEscape(value) {
  const str = String(value ?? '');
  if (typeof globalThis.CSS?.escape === 'function') return globalThis.CSS.escape(str);
  return str.replace(/["\\]/g, '\\$&');
}

export function isDialogOpen(doc = document) {
  return [...doc.querySelectorAll('dialog')].some(dialog => dialog.open);
}

function attributeNames(el) {
  if (typeof el.getAttributeNames === 'function') return el.getAttributeNames();
  if (el.attrs instanceof Map) return [...el.attrs.keys()];
  return [];
}

function isFocusableCandidate(el) {
  return Boolean(el && !el.disabled && !el.hidden);
}

export function elementSelectors(el, root = document) {
  if (!el || !el.tagName) return [];
  const selectors = [];
  const tag = el.tagName.toLowerCase();
  if (el.id) selectors.push(`#${cssEscape(el.id)}`);
  if (tag === 'summary' && el.parentElement?.dataset?.feedPanel) {
    selectors.push(`details[data-feed-panel="${cssEscape(el.parentElement.dataset.feedPanel)}"] summary`);
  }
  const dataAttrs = attributeNames(el)
    .filter(name => name.startsWith('data-') && name !== 'data-open')
    .sort();
  if (dataAttrs.length) {
    const exact = dataAttrs.map(name => {
      const value = el.getAttribute(name);
      return value === '' ? `[${name}]` : `[${name}="${cssEscape(value)}"]`;
    }).join('');
    selectors.push(`${tag}${exact}`);
    if (el.hasAttribute('data-plan-day')) {
      const ariaLabel = el.getAttribute('aria-label');
      if (ariaLabel) selectors.push(`${tag}[data-plan-day][aria-label="${cssEscape(ariaLabel)}"]`);
    }
    if (el.hasAttribute('data-notes-page')) {
      selectors.push(`${tag}[data-notes-page]`);
    }
  }
  if (tag === 'a' && el.getAttribute('href')) {
    selectors.push(`a[href="${cssEscape(el.getAttribute('href'))}"]`);
  }
  if (tag === 'button' && el.closest?.('[data-feed-form]')) {
    selectors.push('[data-feed-form] button');
  }
  if (tag === 'pre' && el.hasAttribute('tabindex') && el.getAttribute('aria-label')) {
    selectors.push(`pre[aria-label="${cssEscape(el.getAttribute('aria-label'))}"]`);
  }
  if (!selectors.length && root && el.getAttribute?.('aria-label')) {
    selectors.push(`${tag}[aria-label="${cssEscape(el.getAttribute('aria-label'))}"]`);
  }
  return [...new Set(selectors)];
}

export function captureFocus(root, { fallbackSelectors = [] } = {}) {
  const fallbacks = (Array.isArray(fallbackSelectors) ? fallbackSelectors : [fallbackSelectors]).filter(Boolean);
  const active = document.activeElement;
  const inside = Boolean(root && active && active !== root && root.contains(active));
  if (!inside && !fallbacks.length) return null;
  const selectors = inside ? elementSelectors(active, root) : [];
  let indexedFallback = null;
  if (inside && active.hasAttribute('data-plan-day')) {
    const siblings = [...root.querySelectorAll('[data-plan-day]')];
    const index = siblings.indexOf(active);
    if (index >= 0) indexedFallback = { selector: '[data-plan-day]', index };
  }
  const selection = inside && active.tagName === 'INPUT' && ['text', 'search', 'email', 'url', 'tel'].includes(active.type) && typeof active.selectionStart === 'number'
    ? [active.selectionStart, active.selectionEnd]
    : null;
  return { selectors, indexedFallback, fallbackSelectors: fallbacks, selection };
}

export function restoreFocus(root, snapshot, { preventScroll = false } = {}) {
  if (!root || !snapshot) return null;
  const openDialog = [...document.querySelectorAll('dialog')].find(dialog => dialog.open);
  if (openDialog && !openDialog.contains(root)) return null;
  const focusOptions = preventScroll ? { preventScroll: true } : undefined;
  const apply = candidate => {
    if (!isFocusableCandidate(candidate)) return null;
    if (/^H[1-6]$/.test(candidate.tagName) && !candidate.hasAttribute('tabindex')) {
      candidate.setAttribute('tabindex', '-1');
    }
    candidate.focus(focusOptions);
    if (snapshot.selection && candidate.tagName === 'INPUT' && typeof candidate.setSelectionRange === 'function') {
      try { candidate.setSelectionRange(...snapshot.selection); } catch {}
    }
    return candidate;
  };
  for (const selector of snapshot.selectors ?? []) {
    const found = apply(root.querySelector(selector));
    if (found) return found;
  }
  if (snapshot.indexedFallback) {
    const matches = [...root.querySelectorAll(snapshot.indexedFallback.selector)].filter(isFocusableCandidate);
    if (matches.length) {
      const idx = Math.min(snapshot.indexedFallback.index, matches.length - 1);
      const found = apply(matches[idx]);
      if (found) return found;
    }
  }
  for (const selector of snapshot.fallbackSelectors ?? []) {
    const found = apply(root.querySelector(selector) ?? document.querySelector(selector));
    if (found) return found;
  }
  return null;
}
