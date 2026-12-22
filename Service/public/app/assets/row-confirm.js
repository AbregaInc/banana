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
