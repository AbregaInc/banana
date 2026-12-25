import { parseFilters, filterInterval } from './live-filters.js';
import { localDay, stepDay, visibleDays } from './plan-model.js';

export function calendarChunks(days) {
  const chunks = [];
  for (let i = 0; i < days.length; i += 7) {
    chunks.push({
      from: +new Date(days[i] + 'T00:00:00'),
      to: +new Date(stepDay(days[Math.min(i + 6, days.length - 1)], 1) + 'T00:00:00'),
    });
  }
  return chunks;
}

export function agendaDays({ filter, now, planDay, planMode, weekStartWeekday = 2 }) {
  const interval = filterInterval(filter, now, weekStartWeekday);
  if (!interval) return visibleDays(planDay, planMode, weekStartWeekday);
  const days = [];
  for (let d = new Date(interval[0]); d < interval[1]; d.setDate(d.getDate() + 1)) {
    days.push(localDay(+d));
  }
  return days;
}

export function overrideWindowForDays(days) {
  return days.length ? { fromDay: days[0], toDay: days.at(-1) } : null;
}

export function dayInWindow(day, window) {
  return Boolean(window && day >= window.fromDay && day <= window.toDay);
}

export function mergeCalendarSources(filterSources, events) {
  const available = (events ?? [])
    .flatMap((e) => [
      { id: e.calendarID, name: e.calendar },
      ...(e.alsoOn ?? []).map((c) => ({ id: c.calendarID, name: c.calendar })),
    ])
    .filter((s) => s.id);
  const known = new Set(filterSources.map((s) => s.id));
  for (const s of available) {
    if (!known.has(s.id)) {
      filterSources.push(s);
      known.add(s.id);
    }
  }
}

export function readCalendarChunks({ agendas, days, filterMode, fetchChunk }) {
  const key = (filterMode === '1' ? 'filter/' : '') + days.join('/');
  const chunks = calendarChunks(days);
  return agendas.read(key, async (signal) => {
    const pages = await Promise.all(
      chunks.map(({ from, to }) => fetchChunk({ from, to, filterMode, signal }))
    );
    const unique = new Map(
      pages.flatMap((p) => p.events).map((e) => [e.calendarID + ':' + e.id, e])
    );
    return {
      events: [...unique.values()],
      unavailable: pages.flatMap((p) => p.unavailable),
    };
  });
}

export async function loadAgendaData({
  query,
  scope,
  liveFilter,
  getFilterSources,
  setFilter,
  loadFilterSources,
  agendas,
  fetchChunk,
  records,
  windowRecords,
  planDay,
  planMode,
  weekStartWeekday = 2,
  now = new Date(),
  isStale = () => false,
}) {
  let currentFilter = liveFilter;
  if (query) {
    const parsed = parseFilters(query, scope, getFilterSources());
    if (JSON.stringify(parsed) !== JSON.stringify(currentFilter)) {
      currentFilter = parsed;
      setFilter(parsed);
    }
  }
  if (currentFilter.issues.length) {
    return { status: 'issues', filter: currentFilter, overrides: null, overrideWindow: null };
  }

  let days = agendaDays({ filter: currentFilter, now, planDay, planMode, weekStartWeekday });
  let filterMode = currentFilter.terms.length ? '1' : '0';
  let overrideWindow = overrideWindowForDays(days);

  const sourcesWork = query
    ? loadFilterSources()
    : (loadFilterSources().catch(() => {}), Promise.resolve());

  let [, data, routines, alarms, extras, overrides, wakes] = await Promise.all([
    sourcesWork,
    readCalendarChunks({ agendas, days, filterMode, fetchChunk }),
    records('plan.routine'),
    records('plan.alarm'),
    records('plan.extra'),
    overrideWindow ? windowRecords('plan.override', overrideWindow) : Promise.resolve([]),
    records('core.wakePlan'),
  ]);
  if (isStale()) return undefined;

  mergeCalendarSources(getFilterSources(), data.events);

  if (query) {
    const next = parseFilters(query, scope, getFilterSources());
    if (JSON.stringify(next) !== JSON.stringify(currentFilter)) {
      currentFilter = next;
      setFilter(next);
    }
  }
  if (currentFilter.issues.length) {
    return { status: 'issues', filter: currentFilter, overrides, overrideWindow };
  }

  const nextDays = agendaDays({ filter: currentFilter, now, planDay, planMode, weekStartWeekday });
  const nextFilterMode = currentFilter.terms.length ? '1' : '0';
  if (nextDays.join('/') !== days.join('/') || nextFilterMode !== filterMode) {
    days = nextDays;
    filterMode = nextFilterMode;
    overrideWindow = overrideWindowForDays(days);
    [data, overrides] = await Promise.all([
      readCalendarChunks({ agendas, days, filterMode, fetchChunk }),
      overrideWindow ? windowRecords('plan.override', overrideWindow) : Promise.resolve([]),
    ]);
    if (isStale()) return undefined;
    mergeCalendarSources(getFilterSources(), data.events);
  }

  return {
    status: 'ok',
    filter: currentFilter,
    days,
    data,
    routines,
    alarms,
    extras,
    overrides,
    wakes,
    overrideWindow,
  };
}

export async function resolvePlanOverrides({
  liveFilter,
  hasMatchingRows,
  planDay,
  overrideWindow,
  agendaOverrides,
  fetchDayOverrides,
}) {
  if (liveFilter.terms.some((t) => t.field !== 'text') || !hasMatchingRows) {
    return null;
  }
  if (Array.isArray(agendaOverrides) && dayInWindow(planDay, overrideWindow)) {
    return agendaOverrides;
  }
  return fetchDayOverrides(planDay);
}
