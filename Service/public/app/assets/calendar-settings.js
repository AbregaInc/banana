import { cssEscape } from './focus-coordinator.js';

const fold = text => text.normalize('NFD').replace(/\p{Mark}/gu, '').trim().toLowerCase();

export function distinguishCalendars(calendars) {
  const ids = new Map();
  for (const { title, id } of calendars) {
    const name = fold(title);
    if (!ids.has(name)) ids.set(name, new Set());
    ids.get(name).add(id);
  }
  return calendars.map(c => ({ ...c, detail: ids.get(fold(c.title)).size > 1 ? c.id : '' }));
}

export function calendarFilterSources(accounts) {
  const sources = new Map();
  const choices = accounts.flatMap(({ email, calendars }) =>
    distinguishCalendars(calendars.filter(c => c.included)).map(c => ({ ...c, email, localDetail:c.detail })));
  for (const { id, title, detail, localDetail, email } of distinguishCalendars(choices)) {
    const qualified = `${title} (${email})`;
    const option = localDetail ? `${qualified} · ${id}` : detail ? qualified : title;
    for (const name of [title, qualified, option]) {
      sources.set(JSON.stringify([id, name.toLowerCase()]), { id, name, option });
    }
  }
  return [...sources.values()];
}

export function calendarFilterOptions(sources) {
  const labels = new Map();
  for (const { id, name, option } of sources) {
    if (!labels.has(id)) labels.set(id, new Set());
    labels.get(id).add(option ?? name);
  }
  return [...labels].map(([id, names]) => [id, [...names].join(' · ')]);
}

function calendarGroups({ accounts, ready }) {
  const groups = [], byID = new Map();
  for (const { email, error, calendars } of accounts) {
    const rows = [];
    for (const calendar of distinguishCalendars(calendars)) {
      const row = ready && byID.get(calendar.id);
      const source = { ...calendar, email };
      if (row) row.push(source);
      else {
        rows.push([source]);
        byID.set(calendar.id, rows.at(-1));
      }
    }
    groups.push({ email, error, rows, empty: !calendars.length });
  }
  const linked = [...byID.values()].filter(row => row.length > 1);
  if (!linked.length) return groups;
  for (const group of groups) group.rows = group.rows.filter(row => row.length === 1);
  groups.push({ email: 'Multiple accounts', rows: linked });
  return groups.filter(group => group.rows.length || group.error || group.empty);
}

export function calendarSettingsHTML(data, esc) {
  if (!data.accounts.length) return '<div class="empty"><h2>No connected calendars</h2><p>Connect Google Calendar in Banana on your iPhone or Mac.</p></div>';
  const groups = calendarGroups(data);
  const count = groups.reduce((n, group) => n + group.rows.length, 0);
  const scope = !count ? '' : data.ready
    ? '<p class="calendar-scope">Hidden calendars don’t affect availability. Changes sync across Banana on your devices.</p>'
    : '<p class="notice">Open Banana on your iPhone or Mac to finish syncing before making changes here.</p>';
  const search = count > 1 ? '<input id="calendar-search" type="search" autocomplete="off" placeholder="Name or account" aria-label="Name or account"><p id="calendar-count" role="status"></p>' : '';
  function choice(sources) {
    const c = sources[0], linked = sources.length > 1;
    const identity = sources.map(s => [s.title, s.detail, s.email].filter(Boolean).join(', ')).join(' · ');
    const affiliations = linked ? sources.map(s => `<span>${esc([s.title !== c.title ? s.title : '', s.email].filter(Boolean).join(' · '))}</span>`).join('') : '';
    const detail = sources.some(s => s.detail) ? `<span>${esc(c.id)}</span>` : '';
    function checkbox(key, label, disabled) {
      return `<label><input type="checkbox" data-calendar-choice="${key}" data-calendar-id="${esc(c.id)}"${c[key] ? ' checked' : ''}${disabled ? ' disabled' : ''} aria-label="${label}, ${esc(identity)}">${label}</label>`;
    }
    return `<div class="calendar-choice" data-calendar-key="${esc(fold(identity))}">
      <div><h3>${esc(c.title)}</h3>${detail}${affiliations}</div>
      <div class="calendar-switches">
        ${checkbox('included', 'Show', !data.ready)}
        ${checkbox('notifications', !c.included && c.notifications ? 'Alerts paused' : 'Alerts', !data.ready || !c.included)}
      </div></div>`;
  }
  const body = groups.map(({ email, error, rows }) => {
    const message = error === 'reconnect' ? 'Reconnect this account in Banana on your iPhone or Mac.'
      : error ? 'Could not load calendars. <button class="text-button" data-retry>Try again</button>'
      : !rows.length ? 'No calendars available for this account.' : '';
    return `<section class="calendar-account"><h2>${esc(email)}</h2>${message ? `<p class="notice">${message}</p>` : ''}${rows.map(choice).join('')}</section>`;
  }).join('');
  return `<div class="calendar-settings">${scope}${search}${body}</div>`;
}

export function filterCalendars(root, query) {
  const input = root.querySelector('#calendar-search');
  if (!input) return;
  if (input.value !== query) input.value = query;
  const terms = fold(query).split(/\s+/).filter(Boolean);
  let count = 0;
  for (const group of root.querySelectorAll('.calendar-account')) {
    const rows = group.querySelectorAll('[data-calendar-key]');
    if (!rows.length) continue;
    const previous = count;
    for (const row of rows) {
      row.hidden = !terms.every(term => row.dataset.calendarKey.includes(term));
      if (!row.hidden) count++;
    }
    group.hidden = previous === count;
  }
  root.querySelector('#calendar-count').textContent = !terms.length ? '' : !count ? 'No matching calendars.' : count === 1 ? '1 calendar' : `${count} calendars`;
}

export async function saveCalendarSetting(input, { root, request, update, render, notice, current }) {
  const { calendarId: calendarID, calendarChoice: preference } = input.dataset;
  const enabled = input.checked;
  const selector = `[data-calendar-choice="${cssEscape(preference)}"][data-calendar-id="${cssEscape(calendarID)}"]`;
  const focusFallback = [selector, '#calendar-search', '[data-retry]'];
  const controls = [...root.querySelectorAll('[data-calendar-choice]:enabled')];
  for (const control of controls) control.disabled = true;
  try {
    await request('/app/api/calendars', { method:'PUT', headers:{'Content-Type':'application/json'}, body:JSON.stringify({calendarID, preference, enabled}) });
    const refreshed = await update(focusFallback);
    if (!current()) return;
    if (!refreshed) await render(false, { focusFallback });
    if (!current()) return;
    const applied = root.querySelector(selector);
    if (applied && applied !== input && applied.checked === enabled) notice('Saved.');
    else notice('Could not confirm the change. Refresh to check your calendars.', true);
  } catch (error) {
    if (!current()) return;
    input.checked = !enabled;
    await render(false, { focusFallback });
    const message = error.status === 404 ? 'This calendar is no longer available.'
      : error.status === 409 ? 'Open Banana on your iPhone or Mac to finish syncing.' : error.message;
    if (current()) notice(message, true);
  } finally {
    for (const control of controls) if (control.isConnected) control.disabled = false;
  }
}
