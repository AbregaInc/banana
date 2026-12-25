import test from 'node:test';
import assert from 'node:assert/strict';
import { CalendarWindowCache } from '../public/app/assets/calendar-window-cache.js';
import { parseFilters } from '../public/app/assets/live-filters.js';
import {
  calendarChunks,
  agendaDays,
  overrideWindowForDays,
  dayInWindow,
  readCalendarChunks,
  loadAgendaData,
  resolvePlanOverrides,
} from '../public/app/assets/agenda-loader.js';

const deferred = () => {
  let resolve, reject;
  const promise = new Promise((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
};

const delay = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

test('agenda loader: 30-day filtered search dispatches all 5 seven-day chunks concurrently and preserves merge order and deduplication', async () => {
  const now = new Date(2026, 9, 21, 12, 0, 0);
  const filter = parseFilters('last 30 days', 'plan');
  const days = agendaDays({ filter, now, planDay: '2026-10-21', planMode: 'week', weekStartWeekday: 2 });
  assert.equal(days.length, 30);
  assert.equal(calendarChunks(days).length, 5);

  const agendas = new CalendarWindowCache();
  const gates = [];
  const started = [];

  const readPromise = readCalendarChunks({
    agendas,
    days,
    filterMode: '1',
    fetchChunk: ({ from, to, filterMode, signal }) => {
      const gate = deferred();
      started.push({ from, to, filterMode, signal });
      gates.push(gate);
      return gate.promise;
    },
  });

  await Promise.resolve();
  assert.equal(started.length, 5);
  assert.ok(started.every((s) => s.filterMode === '1'));

  gates[4].resolve({
    events: [{ calendarID: 'work', id: 'e4', title: 'Chunk 4' }],
    unavailable: [{ email: 'u4@plan.example', reason: 'retry' }],
  });
  gates[2].resolve({
    events: [
      { calendarID: 'work', id: 'shared', title: 'Shared Updated' },
      { calendarID: 'work', id: 'e2', title: 'Chunk 2' },
    ],
    unavailable: [{ email: 'u2@plan.example', reason: 'retry' }],
  });
  gates[0].resolve({
    events: [
      { calendarID: 'work', id: 'e0', title: 'Chunk 0' },
      { calendarID: 'work', id: 'shared', title: 'Shared Initial' },
    ],
    unavailable: [{ email: 'u0@plan.example', reason: 'reconnect' }],
  });
  gates[3].resolve({ events: [{ calendarID: 'work', id: 'e3', title: 'Chunk 3' }], unavailable: [] });
  gates[1].resolve({ events: [{ calendarID: 'work', id: 'e1', title: 'Chunk 1' }], unavailable: [] });

  const merged = await readPromise;
  assert.deepEqual(
    merged.events.map((e) => `${e.id}:${e.title}`),
    ['e0:Chunk 0', 'shared:Shared Updated', 'e1:Chunk 1', 'e2:Chunk 2', 'e3:Chunk 3', 'e4:Chunk 4']
  );
  assert.deepEqual(
    merged.unavailable.map((u) => u.email),
    ['u0@plan.example', 'u2@plan.example', 'u4@plan.example']
  );
});

test('agenda loader: clearing or evicting CalendarWindowCache aborts all in-flight parallel chunk requests via shared signal', async () => {
  const now = new Date(2026, 9, 21, 12, 0, 0);
  const days = agendaDays({
    filter: parseFilters('last 30 days', 'plan'),
    now,
    planDay: '2026-10-21',
    planMode: 'day',
  });

  const clearCache = new CalendarWindowCache();
  const clearSignals = [];
  const pendingClear = readCalendarChunks({
    agendas: clearCache,
    days,
    filterMode: '1',
    fetchChunk: ({ signal }) => {
      clearSignals.push(signal);
      return new Promise((_, reject) => {
        signal.addEventListener('abort', () => reject(new DOMException('Aborted', 'AbortError')));
      });
    },
  });

  await Promise.resolve();
  assert.equal(clearSignals.length, 5);
  assert.ok(clearSignals.every((s) => s.aborted === false));
  clearCache.clear();
  assert.ok(clearSignals.every((s) => s.aborted === true));
  await assert.rejects(pendingClear, /Aborted/);

  const evictCache = new CalendarWindowCache(1);
  const evictSignals = [];
  const pendingEvict = readCalendarChunks({
    agendas: evictCache,
    days,
    filterMode: '1',
    fetchChunk: ({ signal }) => {
      evictSignals.push(signal);
      return new Promise((_, reject) => {
        signal.addEventListener('abort', () => reject(new DOMException('Aborted', 'AbortError')));
      });
    },
  });

  await Promise.resolve();
  assert.equal(evictSignals.length, 5);
  await readCalendarChunks({
    agendas: evictCache,
    days: ['2026-10-21'],
    filterMode: '0',
    fetchChunk: async () => ({ events: [], unavailable: [] }),
  });
  assert.ok(evictSignals.every((s) => s.aborted === true));
  await assert.rejects(pendingEvict, /Aborted/);
});

test('agenda loader: non-empty query starts calendar chunks and plan.override before loadFilterSources finishes', async () => {
  const now = new Date(2026, 9, 21, 12, 0, 0);
  const agendas = new CalendarWindowCache();
  const filterSourcesGate = deferred();
  const chunkGates = [];
  const overrideGate = deferred();
  const started = [];
  let filterSources = [];
  let currentFilter = parseFilters('Work last 30 days', 'plan', filterSources);

  const loadPromise = loadAgendaData({
    query: 'Work last 30 days',
    scope: 'plan',
    liveFilter: currentFilter,
    getFilterSources: () => filterSources,
    setFilter: (next) => {
      currentFilter = next;
    },
    loadFilterSources: async () => {
      started.push('filterSources');
      await filterSourcesGate.promise;
      filterSources = [{ id: 'work-id', name: 'Work' }];
    },
    agendas,
    fetchChunk: () => {
      started.push('calendarChunk');
      const gate = deferred();
      chunkGates.push(gate);
      return gate.promise;
    },
    records: async (type) => {
      started.push(`records:${type}`);
      return [];
    },
    windowRecords: async (type, win) => {
      started.push(`window:${type}:${win.fromDay}..${win.toDay}`);
      return overrideGate.promise;
    },
    planDay: '2026-10-21',
    planMode: 'week',
    weekStartWeekday: 2,
    now,
  });

  await Promise.resolve();
  assert.ok(started.includes('filterSources'));
  assert.equal(started.filter((s) => s === 'calendarChunk').length, 5);
  assert.ok(started.some((s) => s.startsWith('window:plan.override:2026-09-22..2026-10-21')));
  assert.ok(started.includes('records:plan.routine'));
  assert.ok(started.includes('records:core.wakePlan'));

  for (const gate of chunkGates) gate.resolve({ events: [], unavailable: [] });
  overrideGate.resolve([]);
  filterSourcesGate.resolve();

  const result = await loadPromise;
  assert.equal(result.status, 'ok');
  assert.ok(result.filter.terms.some((t) => t.field === 'calendar' && t.value === 'work-id'));
});

test('agenda loader: post-settle re-parse returns clarify-filter issues when newly discovered calendars are ambiguous', async () => {
  const agendas = new CalendarWindowCache();
  let filterSources = [];
  let currentFilter = parseFilters('Work today', 'plan', filterSources);

  const result = await loadAgendaData({
    query: 'Work today',
    scope: 'plan',
    liveFilter: currentFilter,
    getFilterSources: () => filterSources,
    setFilter: (next) => {
      currentFilter = next;
    },
    loadFilterSources: async () => {
      filterSources = [
        { id: 'w1', name: 'Work' },
        { id: 'w2', name: 'Work' },
      ];
    },
    agendas,
    fetchChunk: async () => ({ events: [], unavailable: [] }),
    records: async () => [],
    windowRecords: async () => [],
    planDay: '2026-10-21',
    planMode: 'day',
    now: new Date(2026, 9, 21, 12, 0, 0),
  });

  assert.equal(result.status, 'issues');
  assert.equal(result.filter.issues.length, 1);
  assert.match(result.filter.issues[0], /Work/);
});

test('agenda loader: post-settle re-parse runs one follow-up read when newly discovered calendar name changes days interval', async () => {
  const now = new Date(2026, 9, 21, 12, 0, 0);
  const agendas = new CalendarWindowCache();
  let filterSources = [];
  let currentFilter = parseFilters('This Month', 'plan', filterSources);
  const calendarCalls = [];
  const overrideCalls = [];

  const result = await loadAgendaData({
    query: 'This Month',
    scope: 'plan',
    liveFilter: currentFilter,
    getFilterSources: () => filterSources,
    setFilter: (next) => {
      currentFilter = next;
    },
    loadFilterSources: async () => {
      filterSources = [{ id: 'cal-this-month', name: 'This Month' }];
    },
    agendas,
    fetchChunk: async ({ from, to }) => {
      calendarCalls.push({ from, to });
      return { events: [], unavailable: [] };
    },
    records: async () => [],
    windowRecords: async (type, win) => {
      overrideCalls.push({ type, win });
      return [];
    },
    planDay: '2026-10-21',
    planMode: 'day',
    now,
  });

  assert.equal(result.status, 'ok');
  assert.deepEqual(result.days, ['2026-10-21']);
  assert.equal(calendarCalls.length, 6);
  assert.deepEqual(overrideCalls, [
    { type: 'plan.override', win: { fromDay: '2026-10-01', toDay: '2026-10-31' } },
    { type: 'plan.override', win: { fromDay: '2026-10-21', toDay: '2026-10-21' } },
  ]);
});

test('agenda loader: empty query does not wait for or fail on loadFilterSources', async () => {
  const agendas = new CalendarWindowCache();
  const filterSources = [];
  const currentFilter = parseFilters('', 'plan', filterSources);
  const neverSettles = deferred();
  const result = await loadAgendaData({
    query: '',
    scope: 'plan',
    liveFilter: currentFilter,
    getFilterSources: () => filterSources,
    setFilter: () => {},
    loadFilterSources: () => neverSettles.promise,
    agendas,
    fetchChunk: async () => ({ events: [], unavailable: [] }),
    records: async () => [],
    windowRecords: async () => [],
    planDay: '2026-10-21',
    planMode: 'week',
    now: new Date(2026, 9, 21, 12, 0, 0),
  });
  assert.equal(result.status, 'ok');
  assert.equal(result.days.length, 7);

  const failedResult = await loadAgendaData({
    query: '',
    scope: 'plan',
    liveFilter: currentFilter,
    getFilterSources: () => filterSources,
    setFilter: () => {},
    loadFilterSources: () => Promise.reject(new Error('calendars unavailable')),
    agendas: new CalendarWindowCache(),
    fetchChunk: async () => ({ events: [], unavailable: [] }),
    records: async () => [],
    windowRecords: async () => [],
    planDay: '2026-10-21',
    planMode: 'week',
    now: new Date(2026, 9, 21, 12, 0, 0),
  });
  assert.equal(failedResult.status, 'ok');
});

test('plans override reuse: week mode reuses weekly plan.override with zero trailing single-day lookups', async () => {
  const agendas = new CalendarWindowCache();
  const filterSources = [];
  const currentFilter = parseFilters('', 'plan', filterSources);
  const overrideRequests = [];
  const weeklyOverrides = [{ id: 'r1|main|2026-10-21', fields: { completed: true } }];

  const agendaResult = await loadAgendaData({
    query: '',
    scope: 'plan',
    liveFilter: currentFilter,
    getFilterSources: () => filterSources,
    setFilter: () => {},
    loadFilterSources: async () => {},
    agendas,
    fetchChunk: async () => ({ events: [], unavailable: [] }),
    records: async () => [],
    windowRecords: async (type, win) => {
      overrideRequests.push({ type, win });
      return weeklyOverrides;
    },
    planDay: '2026-10-21',
    planMode: 'week',
    weekStartWeekday: 2,
    now: new Date(2026, 9, 21, 12, 0, 0),
  });

  assert.equal(overrideRequests.length, 1);
  assert.deepEqual(overrideRequests[0].win, { fromDay: '2026-10-19', toDay: '2026-10-25' });
  assert.equal(dayInWindow('2026-10-21', agendaResult.overrideWindow), true);

  let trailingCalls = 0;
  const resolved = await resolvePlanOverrides({
    liveFilter: currentFilter,
    hasMatchingRows: true,
    planDay: '2026-10-21',
    overrideWindow: agendaResult.overrideWindow,
    agendaOverrides: agendaResult.overrides,
    fetchDayOverrides: async (day) => {
      trailingCalls++;
      overrideRequests.push({ type: 'plan.override', win: { fromDay: day, toDay: day } });
      return [];
    },
  });

  assert.equal(trailingCalls, 0);
  assert.equal(overrideRequests.length, 1);
  assert.equal(resolved, weeklyOverrides);
});

test('plans override reuse: non-text filter terms skip trailing single-day lookup; out-of-window text filter falls back', async () => {
  let trailingCalls = 0;
  const skipped = await resolvePlanOverrides({
    liveFilter: parseFilters('last 30 days', 'plan'),
    hasMatchingRows: true,
    planDay: '2026-10-21',
    overrideWindow: { fromDay: '2026-09-01', toDay: '2026-09-30' },
    agendaOverrides: [],
    fetchDayOverrides: async () => {
      trailingCalls++;
      return [];
    },
  });
  assert.equal(skipped, null);
  assert.equal(trailingCalls, 0);

  const fallbackOverrides = [{ id: 'r1|main|2026-10-21', fields: { completed: true } }];
  const fetched = await resolvePlanOverrides({
    liveFilter: parseFilters('Morning', 'plan'),
    hasMatchingRows: true,
    planDay: '2026-10-21',
    overrideWindow: { fromDay: '2026-09-01', toDay: '2026-09-30' },
    agendaOverrides: [],
    fetchDayOverrides: async (day) => {
      trailingCalls++;
      assert.equal(day, '2026-10-21');
      return fallbackOverrides;
    },
  });
  assert.equal(trailingCalls, 1);
  assert.equal(fetched, fallbackOverrides);
});

test('agenda loader: stale-pass guard discards results across initial load and follow-up read', async () => {
  let stale = false;
  const gate = deferred();
  const initialWork = loadAgendaData({
    query: 'today',
    scope: 'plan',
    liveFilter: parseFilters('today', 'plan'),
    getFilterSources: () => [],
    setFilter: () => {},
    loadFilterSources: () => gate.promise,
    agendas: new CalendarWindowCache(),
    fetchChunk: async () => ({ events: [], unavailable: [] }),
    records: async () => [],
    windowRecords: async () => [],
    planDay: '2026-10-21',
    planMode: 'day',
    isStale: () => stale,
  });
  stale = true;
  gate.resolve();
  assert.equal(await initialWork, undefined);

  let followUpStale = false;
  let chunkCalls = 0;
  const followUpGate = deferred();
  let filterSources = [];
  let currentFilter = parseFilters('This Month', 'plan', filterSources);
  const followUpWork = loadAgendaData({
    query: 'This Month',
    scope: 'plan',
    liveFilter: currentFilter,
    getFilterSources: () => filterSources,
    setFilter: (next) => {
      currentFilter = next;
    },
    loadFilterSources: async () => {
      filterSources = [{ id: 'cal-1', name: 'This Month' }];
    },
    agendas: new CalendarWindowCache(),
    fetchChunk: async () => {
      chunkCalls++;
      if (chunkCalls > 5) return followUpGate.promise;
      return { events: [], unavailable: [] };
    },
    records: async () => [],
    windowRecords: async () => [],
    planDay: '2026-10-21',
    planMode: 'day',
    now: new Date(2026, 9, 21, 12, 0, 0),
    isStale: () => followUpStale,
  });

  await delay(10);
  followUpStale = true;
  followUpGate.resolve({ events: [], unavailable: [] });
  assert.equal(await followUpWork, undefined);
});

test('controlled timing: 30-day filtered Plans load completes in one parallel wave vs sequential waterfall', async () => {
  const latencyMs = 35;
  const now = new Date(2026, 9, 21, 12, 0, 0);
  const query = 'Work last 30 days';

  const seqStart = performance.now();
  await delay(latencyMs);
  const seqDays = agendaDays({
    filter: parseFilters(query, 'plan', [{ id: 'work-id', name: 'Work' }]),
    now,
    planDay: '2026-10-21',
    planMode: 'week',
  });
  for (const _chunk of calendarChunks(seqDays)) {
    await delay(latencyMs);
  }
  await delay(latencyMs);
  await delay(latencyMs);
  const sequentialMs = performance.now() - seqStart;

  const parStart = performance.now();
  let filterSources = [];
  let currentFilter = parseFilters(query, 'plan', filterSources);
  const result = await loadAgendaData({
    query,
    scope: 'plan',
    liveFilter: currentFilter,
    getFilterSources: () => filterSources,
    setFilter: (next) => {
      currentFilter = next;
    },
    loadFilterSources: async () => {
      await delay(latencyMs);
      filterSources = [{ id: 'work-id', name: 'Work' }];
    },
    agendas: new CalendarWindowCache(),
    fetchChunk: async () => {
      await delay(latencyMs);
      return { events: [], unavailable: [] };
    },
    records: async () => {
      await delay(latencyMs);
      return [];
    },
    windowRecords: async () => {
      await delay(latencyMs);
      return [];
    },
    planDay: '2026-10-21',
    planMode: 'week',
    now,
  });
  const overrides = await resolvePlanOverrides({
    liveFilter: result.filter,
    hasMatchingRows: true,
    planDay: '2026-10-21',
    overrideWindow: result.overrideWindow,
    agendaOverrides: result.overrides,
    fetchDayOverrides: async () => {
      await delay(latencyMs);
      return [];
    },
  });
  const parallelMs = performance.now() - parStart;

  assert.equal(result.status, 'ok');
  assert.equal(overrides, null);
  assert.ok(
    parallelMs < sequentialMs * 0.45,
    `expected parallel (${parallelMs.toFixed(1)}ms) to be <45% of sequential (${sequentialMs.toFixed(1)}ms)`
  );
});
