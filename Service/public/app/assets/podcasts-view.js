export const PODCAST_PAGE_SIZE = 30;

export const PODCAST_TABS = [
  ['history', 'History', 'podcast.listen'],
  ['shows', 'Shows', 'podcast.show'],
  ['transcripts', 'Transcripts', 'podcast.transcript'],
  ['progress', 'Progress', 'podcast.progress'],
];

export function podcastsView({
  getAccount,
  getGeneration,
  getView,
  nextPass,
  isCurrentPass,
  getFilterState,
  matches,
  displayRecords,
  records,
  hasCached,
  fields,
  row,
  listenRow,
  listHTML,
  sortDate,
  empty,
  viewCount,
  num,
  human,
  date,
  duration,
  resetDetailRecords,
  getContentRoot,
  fallbackRender,
  pageSize = PODCAST_PAGE_SIZE,
}) {
  let activeTab = 'history';
  let page = 0;
  let historyCursors = [''];
  let stateGeneration;
  let episodeNamesMemo = null;

  function ensureGeneration(epoch) {
    if (stateGeneration !== epoch) {
      page = 0;
      historyCursors = [''];
      stateGeneration = epoch;
    }
  }

  function resetPagination() {
    page = 0;
    historyCursors = [''];
  }

  function clear() {
    page = 0;
    historyCursors = [''];
    episodeNamesMemo = null;
  }

  async function episodeNamesMap(epoch) {
    if (episodeNamesMemo && episodeNamesMemo.generation === epoch) return episodeNamesMemo.map;
    const listens = await records('podcast.listen');
    if (epoch !== getGeneration()) return new Map();
    const map = new Map(listens.map((r) => [fields(r).episodeID, fields(r).episodeTitle]));
    episodeNamesMemo = { generation: epoch, map };
    return map;
  }

  function tabsHTML() {
    const counts = getAccount()?.counts ?? {};
    return `<div class="tabs" role="group" aria-label="Listening views">${PODCAST_TABS.map(([id, label, type]) =>
      `<button data-podcast-tab="${id}" aria-pressed="${activeTab === id}">${label} · ${num(counts[type] ?? 0)}</button>`
    ).join('')}</div>`;
  }

  function pagerHTML(pageIndex, next) {
    if (!pageIndex && !next) return '';
    return `<nav class="actions" aria-label="Listening pages">${pageIndex ? '<button class="button" data-podcast-page="-1">Previous</button>' : ''}${next ? '<button class="button" data-podcast-page="1">Next</button>' : ''}</nav>`;
  }

  function emptyHTML(query) {
    const account = getAccount();
    return empty(
      'No listening history',
      query
        ? 'No listening matches your search.'
        : account?.shared
          ? 'Shared listening appears after the owner’s devices sync.'
          : 'Your listening will appear after your devices sync.',
    );
  }

  function isTabCached(tab) {
    if (tab === 'shows') return hasCached('podcast.show');
    if (tab === 'transcripts') return hasCached('podcast.transcript') && hasCached('podcast.listen');
    if (tab === 'progress') return hasCached('podcast.progress') && hasCached('podcast.listen');
    return false;
  }

  async function panelHTML(pass, epoch, tab) {
    ensureGeneration(epoch);
    const pageIndex = page;
    const { query, liveFilter } = getFilterState();
    const isStale = () => !isCurrentPass(pass) || epoch !== getGeneration() || getView() !== 'podcasts' || tab !== activeTab;

    if (tab === 'history') {
      const filtered = liveFilter.terms.length > 0;
      let cursor = historyCursors[pageIndex] ?? '';
      const rows = [];
      if (!liveFilter.issues.length) {
        do {
          const result = await displayRecords('podcast.listen', filtered ? 100 : pageSize, cursor);
          if (isStale()) return undefined;
          rows.push(...(filtered ? result.records.filter(matches) : result.records));
          cursor = result.next;
        } while (filtered && cursor !== null && rows.length <= pageSize);
      }
      const next = filtered ? rows.length > pageSize : cursor !== null && !liveFilter.issues.length;
      rows.length = Math.min(rows.length, pageSize);
      if (next && rows.length) historyCursors[pageIndex + 1] = rows.at(-1).cursor;
      const account = getAccount();
      viewCount(
        filtered || liveFilter.issues.length ? rows.length : (account?.counts?.['podcast.listen'] ?? rows.length),
        filtered ? 'records on this page' : 'records',
      );
      resetDetailRecords();
      return (rows.length ? listHTML(rows, listenRow) : emptyHTML(query)) + pagerHTML(pageIndex, next);
    }

    if (tab === 'shows') {
      const shows = await records('podcast.show');
      if (isStale()) return undefined;
      const shown = shows.filter(matches).sort((a, b) => String(fields(a).title).localeCompare(String(fields(b).title)));
      const start = pageIndex * pageSize;
      const pageRows = shown.slice(start, start + pageSize);
      const next = start + pageSize < shown.length;
      viewCount(shown.length);
      resetDetailRecords();
      return (pageRows.length
        ? listHTML(pageRows, (r) => { const f = fields(r); return row(r, f.title || 'Podcast', f.author || '', '', '↗'); })
        : emptyHTML(query)) + pagerHTML(pageIndex, next);
    }

    if (tab === 'transcripts') {
      const [transcripts, episodeNames] = await Promise.all([records('podcast.transcript'), episodeNamesMap(epoch)]);
      if (isStale()) return undefined;
      const q = query.toLowerCase();
      const shown = transcripts.filter((r) => matches(r) || Boolean(q && episodeNames.get(r.id)?.toLowerCase().includes(q)));
      const start = pageIndex * pageSize;
      const pageRows = shown.slice(start, start + pageSize);
      const next = start + pageSize < shown.length;
      viewCount(shown.length);
      resetDetailRecords();
      return (pageRows.length
        ? listHTML(pageRows, (r) => row(r, episodeNames.get(r.id) || 'Episode transcript', human(fields(r).source), '', 'Read ↗'))
        : emptyHTML(query)) + pagerHTML(pageIndex, next);
    }

    const [progress, episodeNames] = await Promise.all([records('podcast.progress'), episodeNamesMap(epoch)]);
    if (isStale()) return undefined;
    const q = query.toLowerCase();
    const shown = sortDate(
      progress.filter((r) => matches(r) || Boolean(q && episodeNames.get(r.id)?.toLowerCase().includes(q))),
      'updatedAt',
    );
    const start = pageIndex * pageSize;
    const pageRows = shown.slice(start, start + pageSize);
    const next = start + pageSize < shown.length;
    viewCount(shown.length);
    resetDetailRecords();
    return (pageRows.length
      ? listHTML(pageRows, (r) => {
        const f = fields(r);
        return row(r, episodeNames.get(r.id) || 'Episode progress', f.completed ? 'Finished' : 'In progress', date(f.updatedAt), duration(f.position));
      })
      : emptyHTML(query)) + pagerHTML(pageIndex, next);
  }

  async function updatePanel() {
    const root = getContentRoot();
    const panel = root?.querySelector('#podcast-panel');
    if (!panel) return fallbackRender();
    for (const button of root.querySelectorAll('[data-podcast-tab]')) {
      button.setAttribute('aria-pressed', String(button.dataset.podcastTab === activeTab));
    }
    const pass = nextPass();
    const epoch = getGeneration();
    const tab = activeTab;
    panel.setAttribute('aria-busy', 'true');
    if (!isTabCached(tab)) panel.innerHTML = '<p class="loading" role="status">Reading your data…</p>';
    try {
      const html = await panelHTML(pass, epoch, tab);
      if (isCurrentPass(pass) && epoch === getGeneration() && getView() === 'podcasts' && tab === activeTab && html !== undefined) {
        panel.innerHTML = html;
      }
    } catch (e) {
      if (isCurrentPass(pass) && epoch === getGeneration() && getView() === 'podcasts' && tab === activeTab && getAccount()) {
        panel.innerHTML = empty('Could not load this view', e.message) + '<button class="button error-action" data-retry>Try again</button>';
      }
    } finally {
      if (isCurrentPass(pass) && epoch === getGeneration() && getView() === 'podcasts' && tab === activeTab) {
        panel.setAttribute('aria-busy', 'false');
      }
    }
  }

  async function render(pass, epoch) {
    const body = await panelHTML(pass, epoch, activeTab);
    if (body === undefined) return undefined;
    return `${tabsHTML()}<div id="podcast-panel">${body}</div>`;
  }

  function switchTab(nextTab) {
    if (!PODCAST_TABS.some(([id]) => id === nextTab) || nextTab === activeTab) return;
    activeTab = nextTab;
    resetPagination();
    return updatePanel();
  }

  function stepPage(delta) {
    const nextPage = Math.max(0, page + delta);
    if (nextPage === page) return;
    page = nextPage;
    return updatePanel();
  }

  return {
    get activeTab() { return activeTab; },
    get page() { return page; },
    render,
    switchTab,
    stepPage,
    resetPagination,
    clear,
  };
}
