import { cssEscape } from './focus-coordinator.js';

export function rowConfirmHTML({ id, action, message, confirmLabel, cancelLabel = 'Cancel', busy = false, escape: esc }) {
  const descId = `row-confirm-msg-${String(action).replace(/[^a-zA-Z0-9_-]/g, '-')}-${String(id).replace(/[^a-zA-Z0-9_-]/g, '-')}`;
  return `<div class="row-confirm" role="group" aria-label="${esc(confirmLabel)}" aria-describedby="${esc(descId)}" data-confirm-bar="${esc(action)}:${esc(id)}"><p id="${esc(descId)}">${esc(message)}</p><div class="row-confirm-actions"><button class="button secondary" type="button" data-confirm-cancel="${esc(id)}" data-confirm-action="${esc(action)}" aria-describedby="${esc(descId)}" ${busy ? 'disabled' : ''}>${esc(cancelLabel)}</button><button class="button danger" type="button" data-confirm-accept="${esc(id)}" data-confirm-action="${esc(action)}" aria-describedby="${esc(descId)}" ${busy ? 'disabled' : ''}>${esc(confirmLabel)}</button></div></div>`;
}

export function focusRowConfirm(root, action, id) {
  const bar = [...root.querySelectorAll('[data-confirm-bar]')].find(el => el.dataset.confirmBar === `${action}:${id}`);
  bar?.querySelector('[data-confirm-cancel]')?.focus();
}

export function focusRowTrigger(root, attribute, id) {
  const trigger = [...root.querySelectorAll(`[${attribute}]`)].find(el => el.getAttribute(attribute) === id);
  trigger?.focus();
}

export function confirmFallbackSelectors(root, { rowAttr, id, sameRowSelectors = [], rowActionSelector = 'button, a', fallbackSelectors = [] }) {
  const rows = [...root.querySelectorAll(`[${rowAttr}]`)];
  const index = rows.findIndex(row => row.getAttribute(rowAttr) === id);
  const selectors = [...sameRowSelectors];
  const neighborIds = [];
  if (index >= 0) {
    if (index + 1 < rows.length) neighborIds.push(rows[index + 1].getAttribute(rowAttr));
    if (index - 1 >= 0) neighborIds.push(rows[index - 1].getAttribute(rowAttr));
  }
  const actionParts = rowActionSelector.split(',').map(part => part.trim()).filter(Boolean);
  for (const neighborId of neighborIds) {
    if (!neighborId) continue;
    const escaped = cssEscape(neighborId);
    for (const actionPart of actionParts) {
      selectors.push(`[${rowAttr}="${escaped}"] ${actionPart}`);
    }
  }
  selectors.push(...fallbackSelectors);
  return selectors;
}

export function focusAfterConfirm(root, selectors, { preventScroll = false } = {}) {
  const focusOptions = preventScroll ? { preventScroll: true } : undefined;
  for (const selector of selectors) {
    const candidate = root.querySelector(selector);
    if (!candidate || candidate.disabled || candidate.hidden) continue;
    if (/^H[1-6]$/.test(candidate.tagName) && !candidate.hasAttribute('tabindex')) {
      candidate.setAttribute('tabindex', '-1');
    }
    candidate.focus(focusOptions);
    return candidate;
  }
  return null;
}
