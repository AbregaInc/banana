import test from 'node:test';
import assert from 'node:assert/strict';
import { parseFilters } from '../public/app/assets/live-filters.js';
import { calendarFilterOptions, calendarFilterSources, calendarSettingsHTML, distinguishCalendars, filterCalendars, saveCalendarSetting } from '../public/app/assets/calendar-settings.js';

const esc = value => value.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('"', '&quot;');
const cal = (id, title, included = true, notifications = true) => ({ id, title, included, notifications });
const first = { email:'noor@plan.example', calendars:[cal('shared', 'Office'), cal('day', 'Café'), cal('trip', 'Travel', false)] };
const second = { email:'noor+team@plan.example', calendars:[cal('shared', 'Working hours'), cal('desk', 'Office', true, false)] };
const choices = (accounts, ready = true) => calendarSettingsHTML({ accounts, ready }, esc);

test('synced choices follow calendar ID, preserve aliases and distinguish equal names across accounts', () => {
  const html = choices([first, second]);
  assert.equal(html.match(/data-calendar-choice="included"/g).length, 4);
  assert.equal(html.match(/data-calendar-id="shared"/g).length, 2);
  assert.match(html, /Multiple accounts/);
  assert.match(html, /aria-label="Show, Office, noor@plan.example · Working hours, noor\+team@plan.example"/);
  assert.match(html, /data-calendar-id="desk" aria-label="Alerts, Office, noor\+team@plan.example"/);
  assert.match(html, /data-calendar-id="trip" checked disabled aria-label="Alerts paused, Travel, noor@plan.example"/);
  assert.doesNotMatch(choices([{ ...first, calendars:[cal('office','Office')] }]), /calendar-search/);
});

test('same-account ambiguity gets a visible, escaped identifier only on matching titles', () => {
  const calendars = [cal('a"', 'Café'), cal('b<', 'cafe'), cal('c', 'Plans <img>')];
  assert.deepEqual(distinguishCalendars(calendars).map(c => c.detail), ['a"', 'b<', '']);
  const html = choices([{ email:'noor+<@plan.example', calendars }]);
  assert.match(html, /<span>a&quot;<\/span>/);
  assert.match(html, /aria-label="Alerts, cafe, b&lt;, noor\+&lt;@plan.example"/);
  assert.doesNotMatch(html, /<img>|<span>c<\/span>/);
});

test('pre-sync choices do not merge account-specific legacy states or permit editing', () => {
  const html = choices([first, second], false);
  assert.match(html, /finish syncing/);
  assert.doesNotMatch(html, /Multiple accounts/);
  assert.equal(html.match(/data-calendar-choice="[^"]+"[^>]+ disabled/g).length, 10);
});

test('connection, transient load and empty-account states each have distinct next steps', () => {
  const empty = choices([], false);
  assert.match(empty, /Connect Google Calendar/);
  assert.doesNotMatch(empty, /finish syncing|calendar-choice|data-retry/);
  const errors = choices([
    { ...first, calendars:[], error:'reconnect' },
    { ...second, calendars:[], error:'retry' },
    { email:'noor+guest@plan.example', calendars:[] },
  ]);
  assert.equal(errors.match(/data-retry/g).length, 1);
  assert.match(errors, /Reconnect this account/);
  assert.match(errors, /No calendars available for this account/);
  assert.doesNotMatch(errors, /calendar-scope|calendar-search/);
});

test('local filtering combines words, accounts and aliases, retains unavailable accounts and clears cleanly', () => {
  const rows = ['cafe, noor@plan.example', 'office, noor@plan.example · working hours, noor+team@plan.example'].map(calendarKey => ({ dataset:{ calendarKey } }));
  const groups = [[rows[0]], [rows[1]], []].map(rows => ({ querySelectorAll: () => rows, hidden:false }));
  const input = {}, status = {};
  const root = { querySelectorAll: () => groups, querySelector: sel => sel === '#calendar-search' ? input : status };
  filterCalendars(root, 'TEAM   hours');
  assert.deepEqual(groups.map(g => g.hidden), [true, false, false]);
  assert.equal(status.textContent, '1 calendar');
  assert.equal(input.value, 'TEAM   hours');
  filterCalendars(root, 'CAFÉ');
  assert.deepEqual(rows.map(r => r.hidden), [false, true]);
  filterCalendars(root, 'none');
  assert.equal(status.textContent, 'No matching calendars.');
  filterCalendars(root, '');
  assert.deepEqual(groups.map(g => g.hidden), [false, false, false]);
  assert.equal(status.textContent, '');
});

function fixture() {
  const input = { checked:false, disabled:false, isConnected:true, dataset:{ calendarChoice:'notifications', calendarId:'shared' } };
  const sibling = { disabled:false, isConnected:true };
  const writes = [], notices = [], renders = [];
  const actions = {
    root:{
      querySelectorAll: selector => {
        assert.equal(selector, '[data-calendar-choice]:enabled');
        return [input, sibling];
      },
      querySelector: () => ({ checked:false }),
    },
    request: async (url, options) => {
      assert.ok(input.disabled && sibling.disabled);
      writes.push([url, options.method, JSON.parse(options.body)]);
    },
    update: async () => false,
    render: async (_, { focusFallback }) => renders.push(focusFallback),
    notice: (...args) => notices.push(args),
    current: () => true,
  };
  return { input, sibling, actions, writes, notices, renders };
}

test('busy refresh falls back to a fresh render with the exact control as first focus target', async () => {
  const { input, sibling, actions, writes, notices, renders } = fixture();
  await saveCalendarSetting(input, actions);
  assert.deepEqual(writes, [['/app/api/calendars', 'PUT', {calendarID:'shared', preference:'notifications', enabled:false}]]);
  assert.equal(renders.length, 1);
  assert.equal(renders[0][0], '[data-calendar-choice="notifications"][data-calendar-id="shared"]');
  assert.equal(input.disabled || sibling.disabled, false);
  assert.deepEqual(notices, [['Saved.']]);
});

test('normal refresh does not reload twice or announce success for an unconfirmed write', async () => {
  for (const result of [null, { checked:true }]) {
    const { input, actions, notices, renders } = fixture();
    actions.root.querySelector = () => result;
    actions.update = async () => true;
    await saveCalendarSetting(input, actions);
    assert.equal(renders.length, 0);
    assert.deepEqual(notices, [['Could not confirm the change. Refresh to check your calendars.', true]]);
  }
});

test('failed saves roll back, distinguish missing calendars from sync failures and re-enable controls', async () => {
  for (const [status, message] of [[404, /no longer available/], [409, /finish syncing/], [500, /Network error/]]) {
    const { input, sibling, actions, notices, renders } = fixture();
    actions.request = async () => { throw Object.assign(new Error('Network error'), { status }); };
    await saveCalendarSetting(input, actions);
    assert.ok(input.checked);
    assert.equal(input.disabled || sibling.disabled, false);
    assert.equal(renders.length, 1);
    assert.match(notices[0][0], message);
    assert.equal(notices[0][1], true);
  }
});

test('leaving the page during a save never pulls focus or posts stale notices', async () => {
  const { input, actions, notices, renders } = fixture();
  actions.current = () => false;
  await saveCalendarSetting(input, actions);
  assert.deepEqual(notices, []);
  assert.deepEqual(renders, []);
});

test('Plans keeps account aliases searchable with one option per included calendar and event-only fallback', () => {
  const sources = calendarFilterSources([first, second]);
  assert.deepEqual(calendarFilterOptions([...sources, {id:'event', name:'Guest calendar'}]), [
    ['shared', 'Office (noor@plan.example) · Working hours'],
    ['day', 'Café'],
    ['desk', 'Office (noor+team@plan.example)'],
    ['event', 'Guest calendar'],
  ]);
  assert.equal(parseFilters('Office', 'plan', sources).issues.length, 1);
  assert.equal(parseFilters('Office (noor+team@plan.example)', 'plan', sources).terms[0].value, 'desk');
  assert.equal(parseFilters('Working hours', 'plan', sources).terms[0].value, 'shared');
  const aliases = calendarFilterSources([first, { ...second, calendars:[cal('shared', 'Office')] }]);
  assert.equal(parseFilters('Office', 'plan', aliases).terms[0].value, 'shared');
});

test('Plans distinguishes equal titles in one account without changing calendar IDs', () => {
  const sources = calendarFilterSources([{ ...first, calendars:[cal('p1', 'Planning'), cal('p2', 'Planning')] }]);
  const options = calendarFilterOptions(sources);
  assert.equal(options.length, 2);
  assert.notEqual(options[0][1], options[1][1]);
  for (const [id, label] of options) assert.equal(parseFilters(label, 'plan', sources).terms[0].value, id);
});
