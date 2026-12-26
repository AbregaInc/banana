import { distinguishCalendars } from './calendar-settings.js';
import { shareFeedControls } from './share-feeds.js';
import { confirmFallbackSelectors, focusAfterConfirm, focusRowConfirm, focusRowTrigger, rowConfirmHTML } from './row-confirm.js';
import { elementSelectors, isDialogOpen } from './focus-coordinator.js';
const sections = {
  personalPlan: ['Routines & reminders', 'Your own routines, alarms and day plans.'],
  workouts: ['Workouts', 'Recorded sessions, Apple Health workout history and workout plans.'],
  health: ['Health trends', 'The health measurements synced from your iPhone.'],
  nutrition: ['Food', 'Meals, photos and saved foods.'],
  taken: ['Taken', 'Supplements, medications and dose history.'],
  notes: ['Notes', 'Voice notes, recordings and transcripts.'],
  listening: ['Listening', 'Shows, listening history, progress and available transcripts.'],
};
const viewNames = {
  overview: 'Overview',
  plans: 'Plans',
  nutrition: 'Food',
  taken: 'Taken',
  workouts: 'Workouts',
  health: 'Health',
  notes: 'Notes',
  podcasts: 'Listening',
};
const blank = () => ({ calendars: [], sections: Object.fromEntries(Object.keys(sections).map(k => [k, false])) });
const key = (sub, id) => JSON.stringify([sub, id]);

export function sharingControls({ request, escape: esc, notice, rerender }) {
  let list = [], accounts = [], received = [], emailEnabled = false, draft = null, dirty = false, selected = '', busy = false, armedRevoke = null, previewTrigger = null, dialogErrorTimer = null;
  const feeds = shareFeedControls({ request, escape: esc, notice });
  const json = async (url, method = 'GET', data) => (await request(url, { method,
    ...(data == null ? {} : { headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(data) }) })).json();
  const picked = (sub, id) => draft.policy.calendars.find(c => c.sub === sub && c.id === id)?.access ?? 'none';
  const hasData = () => draft.policy.calendars.length || Object.values(draft.policy.sections).some(Boolean);
  const validEmail = () => /^[^\s<>@]+@[^\s<>@]+\.[^\s<>@]+$/.test(draft.email.trim());
  function choose(sub, id, access) {
    draft.policy.calendars = draft.policy.calendars.filter(c => key(c.sub, c.id) !== key(sub, id));
    if (access !== 'none') draft.policy.calendars.push({ sub, id, access });
    dirty = true;
  }
  function calendarCounts(policy) {
    const full = policy.calendars.filter(c => c.access === 'details').length;
    const privateBusy = policy.calendars.filter(c => c.access === 'busy').length;
    return [full ? `${full} full calendar${full === 1 ? '' : 's'}` : '', privateBusy ? `${privateBusy} busy-only calendar${privateBusy === 1 ? '' : 's'}` : ''].filter(Boolean);
  }
  function buttons() {
    for (const control of document.querySelectorAll('.share-editor input,.share-editor select')) control.disabled = busy || control.id === 'share-email' && Boolean(draft.publishedVersion);
    for (const button of document.querySelectorAll('[data-share-bulk],[data-share-body],[data-share-revoke],[data-share-action="new"],[data-confirm-accept],[data-confirm-cancel]')) button.disabled = busy;
    for (const button of document.querySelectorAll('[data-share-dialog-publish]')) {
      button.disabled = busy || (button.dataset.shareDialogPublish === 'send' && !emailEnabled);
    }
    const preview = document.querySelector('[data-share-action="preview"]');
    if (preview) preview.disabled = busy || !validEmail() || !hasData();
    for (const button of document.querySelectorAll('[data-share-publish]')) {
      const save = button.dataset.sharePublish === 'publish';
      button.disabled = busy || (save ? !validEmail() || !hasData() : dirty || !draft.previewed || !emailEnabled);
      if (save) button.textContent = dirty || !draft.previewed ? 'Review and save access' : 'Save access';
    }
    const summary = document.querySelector('#share-scope-summary');
    if (summary) {
      const names = Object.entries(draft.policy.sections).filter(([, enabled]) => enabled).map(([id]) => sections[id][0]);
      summary.textContent = [...calendarCounts(draft.policy), ...names, draft.policy.allowFeeds ? 'External data feeds' : ''].filter(Boolean).join(' · ') || 'Nothing selected yet.';
    }
  }
  function setArmedRevoke(id, { restoreFocus = false } = {}) {
    const previous = armedRevoke;
    armedRevoke = id;
    for (const bar of document.querySelectorAll('[data-share-row] [data-confirm-bar]')) bar.remove();
    for (const trigger of document.querySelectorAll('[data-share-revoke]')) trigger.setAttribute('aria-expanded', 'false');
    if (id) {
      const entry = list.find(s => s.id === id);
      const row = [...document.querySelectorAll('[data-share-row]')].find(el => el.dataset.shareRow === id);
      if (row) {
        row.querySelector('[data-share-revoke]')?.setAttribute('aria-expanded', 'true');
        row.insertAdjacentHTML('beforeend', rowConfirmHTML({
          id,
          action: 'revoke-share',
          message: `Remove access for ${entry?.guestName || entry?.email || 'this guest'}? They will immediately lose access to this shared view.`,
          confirmLabel: 'Remove access',
          busy,
          escape: esc,
        }));
        focusRowConfirm(document, 'revoke-share', id);
      }
    } else if (restoreFocus && previous) {
      focusRowTrigger(document, 'data-share-revoke', previous);
    }
  }
  function openPreviewDialog(previewAccount, previewURL, trigger) {
    const dialog = document.querySelector('#share-preview-dialog');
    const body = document.querySelector('#share-preview-content');
    if (!dialog || !body) return;
    if (armedRevoke) setArmedRevoke(null);
    previewTrigger = trigger;
    const views = (previewAccount.views ?? []).filter(v => v !== 'overview').map(v => viewNames[v] ?? v);
    const calendars = calendarCounts(draft.policy);
    const expires = previewAccount.expiresOn ? `Through ${previewAccount.expiresOn} (UTC)` : 'No expiration date';
    const feedScope = previewAccount.dataFeedsAllowed
      ? [
        ...(previewAccount.feedAccess?.sections ?? []).map(k => sections[k]?.[0] ?? k),
        previewAccount.feedAccess?.calendars?.details ? `${previewAccount.feedAccess.calendars.details} full calendar${previewAccount.feedAccess.calendars.details === 1 ? '' : 's'}` : '',
        previewAccount.feedAccess?.calendars?.busy ? `${previewAccount.feedAccess.calendars.busy} busy-only calendar${previewAccount.feedAccess.calendars.busy === 1 ? '' : 's'}` : '',
      ].filter(Boolean).join(' · ') || 'Allowed'
      : 'Not allowed';
    const canPublish = Boolean(previewAccount.canPublish || draft.publishedVersion);
    clearTimeout(dialogErrorTimer);
    const dialogError = dialog.querySelector('#share-preview-error');
    if (dialogError) dialogError.textContent = '';
    body.innerHTML = `<h2 id="share-preview-title">${esc(previewAccount.audience || draft.email)}</h2>
      <dl class="detail-data">
        <div><dt>Allowed views</dt><dd>${esc(views.length ? views.join(', ') : 'Overview')}</dd></div>
        <div><dt>Calendars</dt><dd>${esc(calendars.length ? calendars.join(', ') : 'None')}</dd></div>
        <div><dt>Expiration</dt><dd>${esc(expires)}</dd></div>
        <div><dt>External data feeds</dt><dd>${esc(feedScope)}</dd></div>
      </dl>
      <div class="share-actions">
        ${canPublish ? `<button class="button" type="button" data-share-dialog-publish="publish">Save access</button>` : ''}
        <button class="button ${canPublish ? 'secondary' : ''}" type="button" data-share-dialog-publish="send" ${!emailEnabled ? 'disabled' : ''}>${canPublish ? 'Send invitation again' : 'Send invitation'}</button>
        <a class="text-button" href="${esc(previewURL)}" target="_blank" rel="noopener noreferrer">Open full preview ↗</a>
      </div>
      ${!emailEnabled ? '<p class="notice">Email delivery is not configured. You can prepare and preview a draft.</p>' : ''}`;
    dialog.onclose = () => {
      clearTimeout(dialogErrorTimer);
      const err = dialog.querySelector('#share-preview-error');
      if (err) err.textContent = '';
      if (previewTrigger?.isConnected) previewTrigger.focus();
      previewTrigger = null;
    };
    dialog.onclick = e => {
      if (e.target === dialog) {
        const b = dialog.getBoundingClientRect();
        if (e.clientX < b.left || e.clientX > b.right || e.clientY < b.top || e.clientY > b.bottom) dialog.close();
      }
    };
    if (!dialog.open) dialog.showModal();
  }
  async function render(id = '') {
    armedRevoke = null;
    const personal = id === 'personal';
    const [data, calendars, session] = await Promise.all([json('/app/api/shares'), json('/app/api/calendars'), json('/app/api/session')]);
    list = data.shares; emailEnabled = data.emailEnabled; accounts = calendars.accounts; received = session.shares;
    if (!draft || selected !== id) {
      selected = id;
      const existing = list.find(s => s.id === id && s.status !== 'revoked');
      draft = existing ? { ...existing, policy: structuredClone(existing.draftPolicy) } : { id: null, email: '', policy: blank(), previewed: false };
      dirty = !existing;
    } else if (!dirty && draft.id) {
      const current = list.find(s => s.id === draft.id);
      if (current) draft = { ...current, policy: structuredClone(current.draftPolicy) };
    }
    const checkbox = id => `<label class="share-section"><input type="checkbox" data-share-section="${id}" ${draft.policy.sections[id] ? 'checked' : ''}><span><strong>${sections[id][0]}</strong><small>${sections[id][1]}</small></span></label>`;
    const calendarHTML = accounts.map(a => `<fieldset class="share-account"><legend>${esc(a.email)}</legend>
      ${a.error ? `<p class="notice">${a.error === 'reconnect' ? 'Reconnect this account in Banana to choose its calendars.' : 'This account could not be read. Try Refresh.'}</p>` : ''}
      ${a.calendars.length ? `<div class="share-bulk"><span>Set all in this account</span>${[['none', 'Not shared'], ['busy', 'Busy only'], ['details', 'Full details']].map(([mode, label]) => `<button class="text-button" type="button" aria-label="${label} for all calendars in ${esc(a.email)}" data-share-bulk="${mode}" data-share-sub="${esc(a.sub)}">${label}</button>`).join('')}</div>` : ''}
      ${distinguishCalendars(a.calendars).map(c => `<label class="share-calendar"><span>${esc(c.title)}${c.detail ? `<small>${esc(c.detail)}</small>` : ''}</span><select data-share-calendar="${esc(c.id)}" data-share-sub="${esc(a.sub)}" aria-label="${esc([c.title, c.detail, a.email].filter(Boolean).join(', '))} access">
        ${[['none', 'Not shared'], ['busy', 'Busy only'], ['details', 'Full details']].map(([value, label]) => `<option value="${value}" ${picked(a.sub, c.id) === value ? 'selected' : ''}>${label}</option>`).join('')}</select></label>`).join('')}
      </fieldset>`).join('');
    const available = new Set(accounts.flatMap(a => a.calendars.map(c => key(a.sub, c.id))));
    const unavailable = draft.policy.calendars.filter(c => !available.has(key(c.sub, c.id)));
    const unavailableHTML = unavailable.length ? `<fieldset class="share-account"><legend>Unavailable calendars</legend>
      ${unavailable.map(c => {
        const account = accounts.find(a => a.sub === c.sub);
        const reason = !account ? 'Account no longer connected' : account.error === 'reconnect' ? 'Account needs reconnecting' : account.error ? 'Calendar list could not be read' : 'Calendar is no longer listed';
        return `<label class="share-calendar"><span>${esc(c.id)}<small>${esc(account?.email || '')} · ${reason}</small></span>
          <select data-share-calendar="${esc(c.id)}" data-share-sub="${esc(c.sub)}" aria-label="${esc([c.id, account?.email, reason].filter(Boolean).join(', '))} access">
            <option value="${c.access}" selected>Keep ${c.access === 'busy' ? 'busy only' : 'full details'}</option>
            <option value="none">Not shared</option></select></label>`;
      }).join('')}</fieldset>` : '';
    const current = list.filter(s => s.status !== 'revoked');
    const showEditor = Boolean(id) || current.length === 0;
    const expiry = s => { const date = (s.policy || s.draftPolicy)?.expiresOn; return date ? `${Date.now() >= Date.parse(date) + 86400000 ? 'Expired' : 'Access through'} ${date} (UTC)` : 'No expiration date'; };
    const entries = current.map(s => `<article class="share-invitation" data-share-row="${esc(s.id)}"><div><h3>${esc(s.guestName || s.email)}</h3>${s.guestName ? `<p>${esc(s.email)}</p>` : ''}<span class="share-status">${s.status === 'draft' ? 'Draft · not sent' : s.sendStatus === 'failed' ? 'Email failed · permissions saved' : s.status === 'active' ? 'Connected' : 'Invited'}</span><p>${esc(expiry(s))}</p></div><div class="share-row-actions">${s.policy ? `<a class="text-button" href="/share/${s.id}?preview=published">Preview access ↗</a>` : ''}<a class="text-button" href="#sharing/${s.id}">${s.status === 'draft' ? 'Continue draft' : 'Edit access'}</a>${s.policy ? `<button class="text-button" type="button" data-share-revoke="${esc(s.id)}" aria-expanded="false">Remove access</button>` : ''}</div></article>`).join('');
    const body = ['workouts', 'health', 'nutrition', 'taken'];
    return `<div class="sharing-intro">${personal ? '' : '<p>Guests have read-only access to what you share.</p>'}<div class="share-actions">${personal ? '<a class="text-button" href="#sharing">Guest access</a>' : '<a class="text-button" href="#sharing/personal">Your data feeds</a>'}${showEditor && !draft.id ? '' : '<button class="text-button" type="button" data-share-action="new">Add new guest</button>'}</div></div>
      ${showEditor ? `<section class="share-editor" aria-labelledby="share-editor-title"><div class="section-title"><h2 id="share-editor-title">${personal ? 'New personal feed' : draft.publishedVersion ? 'Edit guest access' : 'Invite a guest'}</h2><span class="share-status">${personal ? 'Read-only connections to your selected data' : draft.publishedVersion ? 'Changes stay private until you publish them' : 'Nothing has been sent'}</span></div>
      ${!personal ? `<label class="share-email">Guest’s Google email<input type="email" id="share-email" autocomplete="email" placeholder="trainer@example.com" value="${esc(draft.email)}" ${draft.publishedVersion ? 'disabled' : ''}><small>Only this Google account can open the invitation.</small></label>` : ''}
      <label class="share-email">Access expiration date<input type="date" id="share-expiry" value="${esc(draft.policy.expiresOn || '')}" min="${new Date().toISOString().slice(0,10)}"><small>Access ends at midnight UTC after this date. Leave blank for no expiration.</small></label>
      ${!personal ? `<label class="share-section"><input type="checkbox" id="share-allow-feeds" ${draft.policy.allowFeeds ? 'checked' : ''}><span><strong>Allow external data feeds</strong></span></label>` : ''}
      <h3>Calendars</h3><p class="subtle">Full details include titles, notes, locations and meeting links. Busy only shows occupied time. New calendars stay private.</p>
      ${calendarHTML || '<p class="subtle">Connect Google Calendar in Banana to choose calendars here.</p>'}${unavailableHTML}
      <div class="share-extra">${checkbox('personalPlan')}</div>
      <div class="share-section-heading"><h3>Body</h3><div><button class="text-button" type="button" data-share-body="all" aria-label="Select all Body sections">Select all</button><button class="text-button" type="button" data-share-body="none" aria-label="Clear Body sections">Clear</button></div></div>
      <div class="share-sections">${body.map(checkbox).join('')}</div>
      <h3>Other parts of Banana</h3><div class="share-sections">${['notes', 'listening'].map(checkbox).join('')}</div>
      <div class="share-review"><h3>${personal ? 'This connection can read' : 'This guest will see'}</h3><p id="share-scope-summary"></p>${!personal ? `<p class="subtle">Preview the complete guest view first. Changing any permission requires a new preview.</p>
      <div class="share-actions"><button class="button" type="button" data-share-action="preview" ${busy || !validEmail() || !hasData() ? 'disabled' : ''}>Preview as guest</button>
      ${draft.publishedVersion ? `<button class="button secondary" type="button" data-share-publish="publish" ${busy || !validEmail() || !hasData() ? 'disabled' : ''}>${dirty || !draft.previewed ? 'Review and save access' : 'Save access'}</button>` : ''}
      <button class="button secondary" type="button" data-share-publish="send" ${dirty || !draft.previewed || busy || !emailEnabled ? 'disabled' : ''}>${draft.publishedVersion ? 'Send invitation again' : 'Send invitation'}</button></div>
      ${!emailEnabled ? '<p class="notice">Email delivery is not configured. You can prepare and preview a draft.</p>' : ''}` : '<section id="share-feed-controls"></section>'}</div></section>` : ''}
      ${!personal && showEditor && list.find(s => s.id === draft.id)?.policy?.allowFeeds ? '<section id="share-feed-controls"></section>' : ''}
      <section><div class="section-title"><h2 id="share-guests-heading">Your guests</h2></div>${entries || '<p class="subtle">No guests yet.</p>'}</section>
      ${received.length ? `<section><div class="section-title"><h2>Shared with you</h2></div>${received.map(s => `<a class="record" href="/share/${s.id}"><strong>${esc(s.owner)}</strong><span>Open shared view ↗</span></a>`).join('')}</section>` : ''}
      <dialog id="share-preview-dialog" aria-labelledby="share-preview-title"><div class="dialog-top"><span class="eyebrow">GUEST PREVIEW</span><button class="text-button" type="button" data-share-preview-close aria-label="Close preview">Close ×</button></div><p class="notice error" id="share-preview-error" role="alert"></p><div id="share-preview-content"></div></dialog>`;
  }
  function change(target) {
    if (!draft) return false;
    if (target.id === 'share-email') { draft.email = target.value; dirty = true; }
    else if (target.id === 'share-expiry') { if (target.value) draft.policy.expiresOn = target.value; else delete draft.policy.expiresOn; dirty = true; }
    else if (target.id === 'share-allow-feeds') { draft.policy.allowFeeds = target.checked; dirty = true; }
    else if (target.dataset.shareSection) { draft.policy.sections[target.dataset.shareSection] = target.checked; dirty = true; }
    else if (target.dataset.shareCalendar) choose(target.dataset.shareSub, target.dataset.shareCalendar, target.value);
    else return false;
    buttons(); return true;
  }
  function keydown(event) {
    if (event.key === 'Escape' && armedRevoke) {
      if (isDialogOpen(document)) return false;
      event.preventDefault();
      setArmedRevoke(null, { restoreFocus: true });
      return true;
    }
    return false;
  }
  async function click(target) {
    const button = target.closest('[data-share-action],[data-share-publish],[data-share-dialog-publish],[data-share-preview-close],[data-share-bulk],[data-share-body],[data-share-revoke],[data-confirm-accept],[data-confirm-cancel]');
    if (!button) return false;
    if ((button.hasAttribute('data-confirm-accept') || button.hasAttribute('data-confirm-cancel')) && button.dataset.confirmAction !== 'revoke-share') return false;
    if (button.hasAttribute('data-share-preview-close')) {
      document.querySelector('#share-preview-dialog')?.close();
      return true;
    }
    if (busy) return true;
    if (button.hasAttribute('data-confirm-cancel') && button.dataset.confirmAction === 'revoke-share') {
      setArmedRevoke(null, { restoreFocus: true });
      return true;
    }
    if (button.dataset.shareRevoke) {
      if (armedRevoke === button.dataset.shareRevoke) setArmedRevoke(null, { restoreFocus: true });
      else setArmedRevoke(button.dataset.shareRevoke);
      return true;
    }
    if (button.dataset.shareAction === 'new') {
      draft = null; dirty = false; selected = ''; armedRevoke = null;
      if (location.hash === '#sharing/new') await rerender(); else location.hash = 'sharing/new';
      return true;
    }
    if (button.dataset.shareBulk) {
      const account = accounts.find(a => a.sub === button.dataset.shareSub);
      const mode = button.dataset.shareBulk;
      const calendarIds = new Set((account?.calendars ?? []).map(c => c.id));
      for (const calendar of account?.calendars ?? []) choose(account.sub, calendar.id, mode);
      for (const select of document.querySelectorAll('select[data-share-calendar]')) {
        if (select.dataset.shareSub === button.dataset.shareSub && calendarIds.has(select.dataset.shareCalendar)) select.value = mode;
      }
      buttons(); return true;
    }
    if (button.dataset.shareBody) {
      const checked = button.dataset.shareBody === 'all';
      for (const sectionKey of ['workouts', 'health', 'nutrition', 'taken']) {
        draft.policy.sections[sectionKey] = checked;
        const input = document.querySelector(`input[data-share-section="${sectionKey}"]`);
        if (input) input.checked = checked;
      }
      dirty = true; buttons(); return true;
    }
    busy = true; buttons();
    let skipRerender = false;
    let focusFallback = null;
    try {
      if (button.hasAttribute('data-confirm-accept') && button.dataset.confirmAction === 'revoke-share') {
        const id = button.dataset.confirmAccept;
        focusFallback = confirmFallbackSelectors(document, {
          rowAttr: 'data-share-row',
          id,
          rowActionSelector: 'a, button',
          fallbackSelectors: ['#share-guests-heading', '[data-share-action="new"]'],
        });
        await json(`/app/api/shares/${id}/revoke`, 'POST', {});
        armedRevoke = null;
        if (draft?.id === id) { draft = null; selected = ''; }
        notice('Access removed. The guest can no longer open this shared view.');
      } else if (button.dataset.shareAction === 'preview' || (button.dataset.sharePublish === 'publish' && (dirty || !draft.previewed))) {
        const saved = (!draft.id || dirty)
          ? await json(draft.id ? `/app/api/shares/${draft.id}/draft` : '/app/api/shares', draft.id ? 'PUT' : 'POST',
            { email: draft.email, policy: draft.policy, ...(draft.id ? { version: draft.version } : {}) })
          : draft;
        const preview = await json(`/app/api/shares/${saved.id}/preview`, 'POST', { version: saved.version });
        draft = { ...saved, policy: structuredClone(saved.draftPolicy ?? draft.policy), previewed: true };
        selected = saved.id; dirty = false;
        const previewAccount = await json(`/app/api/shared/${saved.id}/account?preview=${saved.version}`);
        openPreviewDialog(previewAccount, preview.url, button);
        skipRerender = true;
      } else if (button.dataset.sharePublish || button.dataset.shareDialogPublish) {
        const action = button.dataset.shareDialogPublish || button.dataset.sharePublish;
        const fromDialog = Boolean(button.dataset.shareDialogPublish);
        const triggerSelectors = fromDialog && previewTrigger ? elementSelectors(previewTrigger, document) : elementSelectors(button, document);
        focusFallback = [...triggerSelectors, '[data-share-action="preview"]', '[data-share-publish="publish"]', '[data-share-action="new"]'];
        try {
          const saved = await json(`/app/api/shares/${draft.id}/${action}`, 'POST', { version: draft.version });
          draft = { ...saved, policy: structuredClone(saved.draftPolicy) }; dirty = false;
          if (fromDialog) document.querySelector('#share-preview-dialog')?.close();
          notice(action === 'send' ? 'Invitation sent. They can sign in with their Google account.' : 'Guest access updated.');
        } catch (e) {
          if (fromDialog) {
            const dialogError = document.querySelector('#share-preview-error');
            if (dialogError) {
              clearTimeout(dialogErrorTimer);
              if (dialogError.textContent === e.message) {
                dialogError.textContent = '';
                dialogErrorTimer = setTimeout(() => { dialogError.textContent = e.message; }, 20);
              } else {
                dialogError.textContent = e.message;
              }
            }
            skipRerender = true;
          } else {
            throw e;
          }
        }
      }
    } catch (e) { notice(e.message, true); }
    finally {
      busy = false;
      if (skipRerender) {
        buttons();
      } else {
        await rerender(focusFallback ? { focusFallback } : undefined);
        if (focusFallback && (!document.activeElement || !document.activeElement.isConnected || document.activeElement === document.body || !document.body?.contains?.(document.activeElement))) {
          focusAfterConfirm(document, focusFallback);
        }
      }
    }
    return true;
  }
  return { render, change, click, keydown, mounted: () => { buttons(); if (selected === 'personal') feeds.mount(document.querySelector('#share-feed-controls'), '/app/api/feeds', { policy: () => structuredClone(draft.policy), baseHeadingLevel: 3 });
      else if (draft?.id) feeds.mount(document.querySelector('#share-feed-controls'), `/app/api/shares/${draft.id}/feeds`, { baseHeadingLevel: 3 }); }, isDirty: () => selected !== 'personal' && dirty,
    clear() { clearTimeout(dialogErrorTimer); feeds.clear(); draft = null; selected = ''; dirty = false; armedRevoke = null; previewTrigger = null; } };
}
