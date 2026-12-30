import { shareFeedControls } from './share-feeds.js';
import {healthTrend,trendSpans,trendChartHTML,matchBucketPoints} from './health-trends.js';
import { CalendarWindowCache } from './calendar-window-cache.js';
import {parseFilters,filterTitle,prepareFilters,dateLabels} from './live-filters.js';
import { decodePacked } from './packed-decode.js';
import { activeSeconds, mergeWorkouts } from './workout-model.js';
import { workoutHTML, recordingHTML, distanceText, exactDuration } from './workout-view.js';
import { eventOnDay, layoutEvents, stepDay, authoredEvents, calendarEventHeight, calendarEventStates, calendarEventLabel, allDayEventText } from './plan-model.js';
import { loadAgendaData, resolvePlanOverrides } from './agenda-loader.js';
import {metrics, period, inPeriod, readings, summary as metricSummary, nights, awakeMinutes, sleepVariation, refreshKind, doseInPeriod, displayMetric, latestReading, defaultHiddenMetrics, STATUS_INTERVAL_MS, shouldCheckStatus} from './health-model.js';
import { sharingControls } from './sharing.js';
import { canViewPage, revealCurrentPage } from './sharing-navigation.js';
import { calendarFilterOptions, calendarFilterSources, calendarSettingsHTML, filterCalendars, saveCalendarSetting } from './calendar-settings.js';
import { captureFocus, isDialogOpen, restoreFocus } from './focus-coordinator.js';
import { podcastsView } from './podcasts-view.js';

const appHome = document.querySelector('meta[name="app-home"]').content;
const $ = (s) => document.querySelector(s);
const escape = (v) => String(v ?? '').replace(/[&<>"']/g, (c) => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const num = (v, digits = 0) => Number.isFinite(Number(v)) ? Number(v).toLocaleString(undefined, { maximumFractionDigits: digits }) : '—';
const date = (v, options = { month:'short', day:'numeric' }) => {
  if (v == null || v === '') return '—';
  const d = new Date(v);
  return Number.isFinite(d.getTime()) ? d.toLocaleDateString(undefined, options) : '—';
};
const time = (v) => v == null ? '' : new Date(v).toLocaleTimeString(undefined, { hour:'numeric', minute:'2-digit' });
const duration = (seconds) => {
  if (!Number.isFinite(seconds) || seconds < 0) return '—';
  const minutes = Math.round(seconds / 60);
  return minutes >= 60 ? `${Math.floor(minutes/60)}h ${minutes%60}m` : `${minutes} min`;
};
const clock = (h, m) => { const d = new Date(); d.setHours(h ?? 0,m ?? 0,0,0); return time(d); };
const human = (s) => String(s ?? '').replace(/([a-z])([A-Z])/g, '$1 $2').replace(/[_-]/g, ' ');
const fields = (r) => r.fields.v && !r.fields.v.$blob && typeof r.fields.v === 'object' ? r.fields.v : r.fields;
const shareMatch = location.pathname.match(/^\/share\/([A-Za-z0-9_-]{22})$/);
const sharedContext = shareMatch ? { id:shareMatch[1], preview:new URL(location.href).searchParams.get('preview') } : null;
function dataURL(path) {
  if(!sharedContext)return `/app/api/${path}`;
  const url=new URL(`/app/api/shared/${sharedContext.id}/${path}`,location.origin);
  if(sharedContext.preview!=null)url.searchParams.set('preview',sharedContext.preview);
  return url.pathname+url.search;
}
const blobURL = (r, field) => dataURL(`blob?${new URLSearchParams({ type:r.type, id:r.id, field })}`);
const section = (title, body, link = '') => `<section><div class="section-title"><h2>${escape(title)}</h2>${link}</div>${body}</section>`;
const empty = (title, description) => `<div class="empty"><h2>${escape(title)}</h2><p>${escape(description)}</p></div>`;
const stat = (label, value, unit='') => `<div><dt>${escape(label)}</dt><dd>${escape(value)}${unit ? ` <small>${escape(unit)}</small>` : ''}</dd></div>`;
const metric = (v, unit = '') => v == null ? '—' : `${num(v,1)}${unit ? ` ${unit}` : ''}`;
const dayKey = (v) => {const d=new Date(v);return `${d.getFullYear()}-${String(d.getMonth()+1).padStart(2,'0')}-${String(d.getDate()).padStart(2,'0')}`;};
const pages = {
  overview:{name:'Overview'},
  calendars:{name:'Calendar'},
  plans:{name:'Plans'},
  nutrition:{name:'Food'},
  taken:{name:'Taken'},
  workouts:{name:'Workouts'},
  health:{name:'Health'},
  podcasts:{name:'Listening'},
  notes:{name:'Notes'},
  sharing:{name:'Sharing'},
  feeds:{name:'Data feeds'},
};
let renderId = 0, lastStatusCheck=0;
let account, view = 'overview', generation = 0, refreshing = false, detailRecords = [], detailGeneration = 0;
let query = '', planDay = dayKey(Date.now());
const agendas = new CalendarWindowCache();
const filterStates=new Map();
let liveFilter=parseFilters('', 'plan'), filterSources=[];
let livePredicate=prepareFilters(liveFilter);
let filterSourcesPromise,filterSourcesLoaded=false;
async function loadFilterSources(){
  if(account.shared||filterSourcesLoaded)return;
  const epoch=generation;
  filterSourcesPromise??=(async()=>{const data=await(await request(dataURL('calendars'))).json();if(epoch!==generation)return;filterSources=calendarFilterSources(data.accounts);filterSourcesLoaded=true;})();
  const work=filterSourcesPromise;
  try{await work;}finally{if(filterSourcesPromise===work)filterSourcesPromise=null;}
}
const filterScope=()=>({plans:'plan',notes:'notes',workouts:'workouts'}[view]??'text');
let planMode='day';try{planMode=localStorage.getItem('banana.plan.mode')==='week'?'week':'day';}catch{}
const calendarScroll = new Map();
const cache = new Map(), pending = new Map(), windowCache = new Map(), windowPending = new Map();
let workoutHistoryError='', healthSnapshot, snapshotPromise, workoutEntries=[], workoutEntriesMemo=null, currentWorkout=null, recordingWorker=null;
let guestHomeSession=null;
let healthDay=dayKey(Date.now()), healthMode='week', hiddenMetrics=new Set();
let trendThrough=stepDay(dayKey(Date.now()),-1),trendDays=90,trendGrouping='day',currentHealthMetric=null;
let trendWindowsMemo=null,metricRecordCache={snapshot:null,key:'',today:'',records:new Map()},sleepSummaryMemo=null,healthWorkoutsMemo=null;
function clearHealthCaches(){trendWindowsMemo=null;metricRecordCache={snapshot:null,key:'',today:'',records:new Map()};sleepSummaryMemo=null;healthWorkoutsMemo=null;}
function activeTrendSpans(){
  const today=dayKey(Date.now());
  if(trendWindowsMemo&&trendWindowsMemo.through===trendThrough&&trendWindowsMemo.days===trendDays&&trendWindowsMemo.today===today)return trendWindowsMemo.windows;
  const windows=trendSpans(trendThrough,trendDays,today);
  trendWindowsMemo={through:trendThrough,days:trendDays,today,windows};
  return windows;
}
const metricPreferenceKey=()=>JSON.stringify(['banana.health.metrics',account?.email,sharedContext?.id??'own']);
function loadMetricPreferences(){try{const value=JSON.parse(localStorage.getItem(metricPreferenceKey()));hiddenMetrics=new Set(Array.isArray(value)?value.filter(v=>typeof v==='string'):defaultHiddenMetrics);}catch{hiddenMetrics=new Set(defaultHiddenMetrics);}}
const viewPreferenceKey=()=>JSON.stringify(['banana.web.view',account?.email,sharedContext?.id??'own']);
function saveViewPreferences(){
  if(!account)return;
  try{localStorage.setItem(viewPreferenceKey(),JSON.stringify({trendThrough,trendDays,trendGrouping,healthDay,healthMode,filters:[...filterStates]}));}
  catch{showNotice('View choices apply for this visit. This browser could not save them.',true);}
}
function loadViewPreferences(){
  trendThrough=stepDay(dayKey(Date.now()),-1);trendDays=90;trendGrouping='day';healthDay=dayKey(Date.now());healthMode='week';filterStates.clear();
  try{
    const saved=JSON.parse(localStorage.getItem(viewPreferenceKey()));if(!saved)return;
    if([7,30,90,365].includes(saved.trendDays))trendDays=saved.trendDays;
    if(['day','week','month'].includes(saved.trendGrouping))trendGrouping=saved.trendGrouping;
    if(/^\d{4}-\d{2}-\d{2}$/.test(saved.trendThrough??''))trendThrough=saved.trendThrough;
    if(/^\d{4}-\d{2}-\d{2}$/.test(saved.healthDay??''))healthDay=saved.healthDay;
    if(['day','week'].includes(saved.healthMode))healthMode=saved.healthMode;
    for(const [key,value]of Array.isArray(saved.filters)?saved.filters:[]){
      if(Object.hasOwn(pages,key)&&typeof value?.query==='string'&&value?.filter?.version===1&&Array.isArray(value.filter.terms)&&Array.isArray(value.filter.issues))filterStates.set(key,value);
    }
  }catch{}
}
const healthWindow=()=>view==='health'?activeTrendSpans().current:period(healthDay,healthMode,account?.weekStartWeekday??2);
function trendControls(){
  const windows=activeTrendSpans(),through=stepDay(windows.current.endDay,-1),yesterday=stepDay(dayKey(Date.now()),-1);
  return `<div class="health-controls trend-controls"><label>Visible range <select data-trend-range aria-label="Visible range">${[[7,'7 days'],[30,'1 month (30 days)'],[90,'3 months (90 days)'],[365,'1 year (365 days)']].map(([n,label])=>`<option value="${n}" ${trendDays===n?'selected':''}>${label}</option>`).join('')}</select></label><label>Group by <select data-trend-group aria-label="Group by">${[['day','Day'],['week','Week'],['month','Month']].map(([value,label])=>`<option value="${value}" ${trendGrouping===value?'selected':''}>${label}</option>`).join('')}</select></label><label>Through <input type="date" aria-label="Through" data-trend-through value="${through}" max="${yesterday}"></label><button class="text-button" data-trend-step="-1">← Previous range</button><button class="text-button" data-trend-step="1" ${through>=yesterday?'disabled':''}>Next range →</button><button class="text-button" data-trend-latest>Latest</button></div><p class="chart-caption">Solid: ${date(windows.current.start)} – ${date(windows.current.end-1)} · Dashed: ${date(windows.previous.start)} – ${date(windows.previous.end-1)}. Finished days only.</p>`;
}
function metricRecord(key,data=healthSnapshot){
  const definition=metrics.find(m=>m[0]===key);if(!definition)return null;
  const distanceUnit=account.preferences?.distanceUnit,today=dayKey(Date.now());
  const stateKey=`${trendThrough}|${trendDays}|${trendGrouping}|${distanceUnit}`;
  if(data===healthSnapshot){
    if(metricRecordCache.snapshot!==data||metricRecordCache.key!==stateKey||metricRecordCache.today!==today){
      metricRecordCache={snapshot:data,key:stateKey,today,records:new Map()};
    }
    const cached=metricRecordCache.records.get(key);
    if(cached)return cached;
  }
  const [,label,rawUnit]=definition,{unit,factor}=displayMetric(key,rawUnit,distanceUnit==='miles');
  const windows=activeTrendSpans();
  const trend=healthTrend(data,key,{through:trendThrough,days:trendDays,group:trendGrouping,factor,today,windows});
  const record={type:'health.metric',id:key,fields:{key,label,unit,trend,latest:latestReading(data,key,factor)}};
  if(data===healthSnapshot)metricRecordCache.records.set(key,record);
  return record;
}
function trendComparison(trend,unit){
  if(trend.previous.value==null)return 'No preceding-period data';
  const change=trend.change==null?'':` · ${trend.change>0?'+':''}${num(trend.change,1)}%`;
  return `Previously ${metric(trend.previous.value,unit+(trend.isCumulative?'/day':''))}${change}`;
}
function trendCaption(trend){
  return `${trend.current.kind} · ${trend.current.recorded} days recorded vs ${trend.previous.recorded} previously`;
}
function periodControls(){if(view==='health')return trendControls();const w=healthWindow();return `<div class="health-controls"><div class="tabs" role="group" aria-label="${pages[view].name} period">${['day','week'].map(m=>`<button data-health-mode="${m}" aria-pressed="${healthMode===m}">${m==='day'?'Day':'Week'}</button>`).join('')}</div><div class="period-stepper"><button class="text-button" data-health-step="-1" aria-label="Previous ${healthMode}">←</button><label>Date <input type="date" id="health-day" value="${healthDay}"></label><button class="text-button" data-health-step="1" aria-label="Next ${healthMode}">→</button></div><button class="text-button" data-health-today>Today</button><span>${date(w.start)}${healthMode==='week'?` – ${date(w.end-1)}`:''}</span></div>`;}

const sharing=sharingControls({request,escape,notice:showNotice,rerender:render});
const receivedFeeds=shareFeedControls({request,escape,notice:showNotice});
const podcastsController=podcastsView({
  getAccount:()=>account,
  getGeneration:()=>generation,
  getView:()=>view,
  nextPass:()=>++renderId,
  isCurrentPass:(pass)=>pass===renderId,
  getFilterState:()=>({query,liveFilter}),
  matches,
  displayRecords,
  records,
  hasCached:(type)=>cache.has(type),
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
  resetDetailRecords:()=>{detailRecords=[];},
  getContentRoot:()=>$('#content'),
  fallbackRender:()=>render(),
});
const canView=id=>canViewPage(account,id);

async function request(path, options = {}) {
  const r = await fetch(path, { credentials:'same-origin', cache:'no-store', ...options });
  if (r.status === 401) { signedOut(); throw new Error('Sign in again to open your space.'); }
  if (!r.ok) {
    const data=await r.json().catch(()=>({}));
    if(sharedContext&&r.status===403&&data.error==='access_unavailable')showAccessUnavailable();
    const message=typeof data.error==='string'&&!/^[a-z_]+$/.test(data.error)?data.error:r.status===404?'This file is not available yet.':r.status===403?'This view is not available to this Google account.':'Could not reach Banana. Please try again.';
    const error=new Error(message);error.status=r.status;throw error;
  }
  return r;
}
async function records(type) {
  if(account?.shared&&!account.allowedTypes.includes(type))return [];
  if (cache.has(type)) return cache.get(type);
  if (pending.has(type)) return pending.get(type);
  const current = generation;
  const work = (async () => {
    const all = []; let after = '';
    do {
      const data = await (await request(dataURL(`records?${new URLSearchParams({ type, after })}`))).json();
      all.push(...data.records.map((r) => ({ ...r, type })));
      after = data.next;
      if (current !== generation) throw new Error('View changed.');
    } while (after != null);
    cache.set(type,all); return all;
  })();
  pending.set(type,work);
  try { return await work; } finally { if(pending.get(type) === work) pending.delete(type); }
}
function windowKey(type, params = {}) {
  const parts = [type];
  for (const k of ['from','to','fromDay','toDay']) if (params[k] != null) parts.push(`${k}=${params[k]}`);
  return parts.join('|');
}
async function windowRecords(type, params = {}) {
  if(account?.shared&&!account.allowedTypes.includes(type))return [];
  const key = windowKey(type, params);
  if (windowCache.has(key)) return windowCache.get(key);
  if (windowPending.has(key)) return windowPending.get(key);
  const current = generation;
  const work = (async () => {
    const all = []; let after = '';
    do {
      const paramsQuery = new URLSearchParams({ type, after });
      for (const k of ['from','to','fromDay','toDay']) if (params[k] != null) paramsQuery.set(k, String(params[k]));
      const data = await (await request(dataURL(`records?${paramsQuery}`))).json();
      all.push(...data.records.map((r) => ({ ...r, type })));
      after = data.next;
      if (current !== generation) throw new Error('View changed.');
    } while (after != null);
    windowCache.set(key,all); return all;
  })();
  windowPending.set(key,work);
  try { return await work; } finally { if(windowPending.get(key) === work) windowPending.delete(key); }
}
async function displayRecords(type, limit, after = '') {
  if(account?.shared && !account.allowedTypes.includes(type)) return { records: [], next: null };
  const params = new URLSearchParams({type, limit, after, order:'display'});
  const page = await (await request(dataURL(`records?${params}`))).json();
  return { records:page.records.map(r => ({...r,type})), next:page.next };
}
const packedWorkers = new Set();
function terminatePackedWorkers(scope = null) {
  for (const entry of [...packedWorkers]) {
    if (scope && entry.scope !== scope) continue;
    entry.cancel();
  }
}
async function packed(r, field, marker = false, scope = 'general') {
  const buffer = await (await request(blobURL(r, field))).arrayBuffer();
  if (typeof Worker === 'undefined') return decodePacked(buffer, marker);
  return new Promise((resolve, reject) => {
    let worker;
    try {
      worker = new Worker(new URL('./packed-worker.js', import.meta.url), { type: 'module' });
    } catch {
      reject(new Error('Could not read this data. Please try again.'));
      return;
    }
    let settled = false;
    const cleanup = () => {
      packedWorkers.delete(entry);
      worker.onmessage = null;
      worker.onerror = null;
      worker.onmessageerror = null;
      worker.terminate();
    };
    const settle = (fn, value) => {
      if (settled) return;
      settled = true;
      cleanup();
      fn(value);
    };
    const entry = {
      scope,
      cancel: () => settle(reject, new Error('Cancelled.')),
    };
    packedWorkers.add(entry);
    worker.onmessage = ({ data }) => {
      if (data?.error) settle(reject, new Error(data.error));
      else settle(resolve, data?.result);
    };
    worker.onerror = () => settle(reject, new Error('Could not read this data. Please try again.'));
    worker.onmessageerror = () => settle(reject, new Error('Could not read this data. Please try again.'));
    try {
      worker.postMessage({ buffer, marker }, [buffer]);
    } catch (error) {
      settle(reject, error);
    }
  });
}
async function snapshot() {
  if (healthSnapshot) return healthSnapshot;
  if (snapshotPromise) return snapshotPromise;
  const current = generation;
  const work = snapshotPromise = (async () => {
    const rows = await records('health.snapshot');
    const r = rows.find((r) => r.fields.v?.$blob);
    const result = r ? await packed(r,'v',true) : null;
    if(current === generation) healthSnapshot = result;
    return result;
  })();
  try { return await work; } finally { if(snapshotPromise === work) snapshotPromise = null; }
}
function openAttr(r) { const i=detailRecords.push(r)-1; return `data-open="${i}"`; }
function row(r, title, sub = '', stamp = '', meta = '', foot = '') {
  return `<button class="record" ${openAttr(r)}><span class="record-date">${escape(stamp)}</span><span class="record-body">${r.type==='food.meal'&&fields(r).photoIDs?.length?`<span class="meal-thumbnail"><img src="${escape(blobURL({type:'food.mealPhoto',id:fields(r).photoIDs[0]},'v'))}" width="76" height="76" loading="lazy" alt="Photo of this meal"></span>`:''}<span class="record-copy"><span class="record-title">${escape(title)}</span>${sub ? `<span class="record-sub">${escape(sub)}</span>` : ''}</span></span><span class="record-meta">${escape(meta || '↗')}${foot ? `<small>${escape(foot)}</small>` : ''}</span></button>`;
}
function matches(r) {
  if(!liveFilter.terms.length)return liveFilter.version===1&&!liveFilter.issues.length;
  const f=fields(r);
  const text=view==='notes'?[f.transcript,f.context?.episodeTitle,f.context?.podcastTitle,f.context?.transcriptExcerpt].filter(Boolean).join('\n'):view==='workouts'?f.activity:JSON.stringify(f);
  return livePredicate({text,date:f.createdAt??f.date??f.start,kind:f.activity,duration:view==='workouts'?activeDuration(f):undefined,archived:Boolean(f.archivedAt)});
}
function filterControls(force=false){
  livePredicate=prepareFilters(liveFilter,{firstWeekday:account?.weekStartWeekday??2});
  const mount=$('#live-filters');if(!mount)return;
  if(!force&&mount.contains(document.activeElement)&&document.activeElement.classList.contains('filter-inline-editor'))return;
  mount.hidden=$('#tools').hidden;
  mount.innerHTML=`<div class="filter-chips">${liveFilter.terms.map((t,i)=>`<span class="filter-chip"><button data-edit-filter="${i}" title="Edit filter">${escape(filterTitle(t))}</button><button data-remove-filter="${i}" aria-label="Remove ${escape(filterTitle(t))}">×</button></span>`).join('')}</div>`;
  const issues=$('#filter-issues');
  if(issues)issues.innerHTML=$('#tools').hidden?'':liveFilter.issues.map(s=>`<p class="filter-issue">${escape(s)}</p>`).join('');
}
function rememberFilters(){filterStates.set(view,{query,filter:structuredClone(liveFilter)});saveViewPreferences();}
function updateFilter(next){
  if(view==='notes'){ notesPage=0; notesCursors=['']; }
  if(view==='podcasts'){ podcastsController.resetPagination(); }
  liveFilter=next;rememberFilters();render(true);
}

function sortDate(list,key='date') { return [...list].sort((a,b) => (Number(fields(b)[key]) || 0)-(Number(fields(a)[key]) || 0)); }
function macros(f) { return (f.items ?? []).reduce((t,i) => { for(const k of Object.keys(t)) t[k] += Number(i.macros?.[k]) || 0; return t; }, {calories:0,proteinGrams:0,carbohydrateGrams:0,fatGrams:0}); }
function mealRow(r) { const f=fields(r),m=macros(f);return row(r,f.name || (f.items??[]).map(i=>i.name).join(', ') || 'Meal', (f.items??[]).map(i=>i.name).join(' · '), date(f.date), `${num(m.calories)} kcal`, time(f.date)); }
function workoutRow(r) {const f=fields(r);return row(r,f.activity || f.name || 'Workout',[f.totalDistance!=null?distanceText(f.totalDistance,account.preferences?.distanceUnit):'',f.source].filter(Boolean).join(' · '),date(f.start),duration(activeDuration(f)),f.avgHeartRate != null ? `${num(f.avgHeartRate)} bpm` : '');}
function activeDuration(f) { return f.durationSeconds ?? activeSeconds(f); }
function listenRow(r) { const f=fields(r); return row(r,f.episodeTitle || 'Listening session',f.podcastTitle || f.place || '',date(f.date), f.endedAt ? duration((f.endedAt-f.date)/1000) : 'Listening',time(f.date)); }
function noteRow(r) { const f=fields(r); return row(r,f.transcript?.slice(0,100) || human(f.kind) || 'Voice note',f.context?.podcastTitle || human(f.status),date(f.createdAt),f.archivedAt ? 'Archived' : '',time(f.createdAt)); }
function routineRow(r, overrides = []) { const f=fields(r),day=view==='plans'?planDay:dayKey(Date.now()),done=overrides.some(o=>o.id===`${r.id}|main|${day}`&&fields(o).completed); return row(r,f.name || f.title || 'Routine', routineDescription(f), clock(f.hour,f.minute),done?'✓ Completed':f.enabled === false ? 'Off' : 'On'); }
function routineDescription(f) { const trigger=f.triggerKind; return [trigger && trigger !== 'time' ? human(trigger) : days(f.weekdays), f.sourceLabel].filter(Boolean).join(' · '); }
function days(a) { return !a?.length ? 'Every day' : a.map(n=>['Sun','Mon','Tue','Wed','Thu','Fri','Sat'][n-1] || '').join(', '); }
function listHTML(rows,renderer) { return `<div class="record-list">${rows.map(renderer).join('')}</div>`; }
function viewCount(n,word='records') { $('#result-count').textContent = `${num(n)} ${word}`; }

async function overview() {

  const counts=account.counts;
  const definitions = [['plans',account.shared&&!account.allowedTypes.includes('plan.routine')?'Plans':'Routines',account.shared&&!account.allowedTypes.includes('plan.routine')?'↗':counts['plan.routine']??0],['nutrition','Meals',counts['food.meal']??0],['workouts','Workouts','↗'],['podcasts','Listening sessions',counts['podcast.listen']??0],['notes','Voice notes',counts['notes.voiceNote']??0],['health','Health','↗',account.consents.health ? '' : 'Not shared yet'],...(account.shared?[['taken','Doses',counts['food.dose']??0]]:[])];
  const summary=`<div class="summary-grid">${definitions.filter(([id])=>canView(id)).map(([id,label,n,foot])=>`<a class="summary" href="#${id}"><span class="summary-label">${label}</span><span class="summary-arrow" aria-hidden="true">↗</span><span class="summary-number">${typeof n==='number'?num(n):n}</span>${foot?`<span class="summary-foot">${foot}</span>`:''}</a>`).join('')}</div>`;
  if(account.shared){
    $('#content').innerHTML=summary;
    return;
  }
  $('#content').innerHTML=summary+`<div id="overview-recent" class="split"><p class="subtle">Reading your latest activity…</p></div>`;
  const current=generation;
  try {
    const today=dayKey(Date.now());
    const [routines,meals,listens,overrides] = await Promise.all([
      displayRecords('plan.routine',4).then(page => page.records),
      displayRecords('food.meal',3).then(page => page.records),
      displayRecords('podcast.listen',3).then(page => page.records),
      windowRecords('plan.override',{fromDay:today,toDay:today}),
    ]);
    if(view!=='overview' || generation!==current) return;
    const recent=$('#overview-recent');if(!recent)return;
    recent.innerHTML = `<div>${section('Your routines',routines.length ? listHTML(routines,r=>routineRow(r,overrides)) : empty('No routines','The routines you make in Banana will appear here.'),'<a href="#plans">All plans ↗</a>')}</div><div>${section(meals.length?'Latest meals':'Latest listening',meals.length?listHTML(meals,mealRow):listens.length?listHTML(listens,listenRow):empty('Nothing here yet','Open Banana on a device to sync your data.'),`<a href="#${meals.length?'nutrition':'podcasts'}">View all ↗</a>`)}</div>`;
  } catch(e) { if(view==='overview' && generation===current && $('#overview-recent')) $('#overview-recent').innerHTML=`<p class="subtle">${escape(e.message)}</p>`; }
}
function dayStep(key,by){return stepDay(key,by);}
function saveCalendarScroll(){const el=$('.calendar-shell');if(el)calendarScroll.set(el.dataset.period,{top:el.scrollTop,left:el.scrollLeft});}
function applyCalendarLayout(){
  const grid=$('.calendar-grid');if(!grid)return;
  grid.style.setProperty('--days',grid.dataset.days);
  for(const el of document.querySelectorAll('[data-grid-start]')){
    const start=Number(el.dataset.gridStart),end=Number(el.dataset.gridEnd),lanes=Number(el.dataset.lanes||1),lane=Number(el.dataset.lane||0);
    el.style.top=`${start/60*58}px`;el.style.height=`${calendarEventHeight(start,end)}px`;
    el.style.left=`calc(${lane/lanes*100}% + 3px)`;el.style.width=`calc(${100/lanes}% - 6px)`;
  }
  for(const el of document.querySelectorAll('[data-hour]'))el.style.top=`${Number(el.dataset.hour)*58}px`;
  for(const el of document.querySelectorAll('[data-now]'))el.style.top=`${Number(el.dataset.now)/60*58}px`;
  const shell=$('.calendar-shell'),kept=calendarScroll.get(shell.dataset.period);
  const headHeight=$('.calendar-day-head')?.getBoundingClientRect().height??0;
  const allHeight=Math.max(0,...[...document.querySelectorAll('.calendar-all')].map(el=>el.getBoundingClientRect().height));
  const stickyHeight=Math.ceil(headHeight+allHeight);
  if(stickyHeight>0)shell.style.scrollPaddingTop=`${stickyHeight}px`;
  shell.scrollTop=kept?.top??(8*58);shell.scrollLeft=kept?.left??0;
}
async function agenda(){
  const requestView=view,requestQuery=query,requestGeneration=generation,requestPass=renderId;
  const isStale=()=>requestPass!==renderId||requestView!==view||requestQuery!==query||requestGeneration!==generation;
  const loaded=await loadAgendaData({
    query,
    scope:filterScope(),
    liveFilter,
    getFilterSources:()=>filterSources,
    setFilter:(next)=>{liveFilter=next;rememberFilters();filterControls();},
    loadFilterSources,
    agendas,
    fetchChunk:async({from,to,filterMode,signal})=>(await request(dataURL(`calendar?${new URLSearchParams({from:String(from),to:String(to),filter:filterMode})}`),{signal})).json(),
    records,
    windowRecords,
    planDay,
    planMode,
    weekStartWeekday:account.weekStartWeekday??2,
    isStale,
  });
  if(loaded===undefined)return undefined;
  if(loaded.status==='issues'){
    viewCount(0,'items');
    return {html:empty('Clarify your filter',loaded.filter.issues.join(' ')),overrides:loaded.overrides,overrideWindow:loaded.overrideWindow};
  }
  const {days,data,routines,alarms,extras,overrides,wakes,overrideWindow}=loaded;
  const authored=authoredEvents({routines,alarms,extras,overrides,wakePlan:wakes[0]?fields(wakes[0]):null,meetings:data.events,days});
  const calendarLink = !account.shared && canView('calendars') ? '<a class="calendar-settings-link" href="#calendars">Calendar settings</a>' : '';
  const shown=[...data.events,...authored].filter(e=>!liveFilter.terms.length?livePredicate():livePredicate({text:[e.title,e.description,e.location].filter(Boolean).join(' '),date:+new Date(e.start.dateTime??e.start.date+'T00:00:00'),end:+new Date(e.end.dateTime??e.end.date+'T00:00:00'),calendarIDs:[e.calendarID,...(e.alsoOn??[]).map(x=>x.calendarID)],kind:e.cue?'routine':e.meeting?'meeting':'event',status:e.response??'accepted',allDay:e.allDay,person:(e.attendees??[]).map(a=>a.name+' '+a.email).join(' ')}));viewCount(shown.length,'items');
  if(liveFilter.terms.length||liveFilter.issues.length) {
    const unavailable=data.unavailable.length?'<p class="notice">Some calendars could not be read. Results are incomplete.</p>':'';
    const rows=shown.map(e=>`<button class="record" ${openAttr(e.record??{id:e.id,type:'calendar.event',fields:e})}><span class="record-date">${escape(date(e.start.dateTime??e.start.date))}</span><span class="record-body"><span class="record-copy"><span class="record-title">${escape(e.title)}</span><span class="record-sub">${escape(e.calendar)} · ${escape(e.allDay?'All day':time(e.start.dateTime))}</span></span></span></button>`).join('');
    return {html:section(`Matching events · ${escape(date(+new Date(days[0]+'T12:00:00')))}–${escape(date(+new Date(days.at(-1)+'T12:00:00')))}`,unavailable+(rows?`<div class="record-list">${rows}</div>`:empty('No matching events',liveFilter.issues.length?'Clarify the filter above.':'Try widening the date range or removing a filter.')),calendarLink),overrides,overrideWindow};
  }

  const amount=planMode==='week'?7:1;
  const toolbar=`<div class="agenda-toolbar"><div class="period-controls"><button class="text-button" data-plan-day="${dayStep(planDay,-amount)}" aria-label="Previous ${planMode}">←</button><button class="text-button" data-plan-day="${dayKey(Date.now())}">Today</button><button class="text-button" data-plan-day="${dayStep(planDay,amount)}" aria-label="Next ${planMode}">→</button></div><div class="tabs view-switch" role="group" aria-label="Plan view">${['day','week'].map(mode=>`<button data-plan-mode="${mode}" aria-pressed="${mode===planMode}">${mode==='day'?'Day':'Week'}</button>`).join('')}</div><label class="date-picker">Date <input type="date" id="plan-day" value="${planDay}" min="${dayStep(dayKey(Date.now()),-365)}" max="${dayStep(dayKey(Date.now()),365)}"></label></div>`;
  const errors=data.unavailable.length?`<p class="notice">${escape([...new Set(data.unavailable.map(e=>e.email))].join(', '))}: ${data.unavailable.some(e=>e.reason==='reconnect')?account.shared?'Ask the owner to reconnect the calendar in Banana.':'Sign in again in Banana on your device to reconnect the calendar.':'some calendars could not be read. Try Refresh.'}</p>`:'';
  const from=new Date(days[0]+'T00:00:00');
  const title=planMode==='day'?date(+from,{weekday:'long',month:'long',day:'numeric'}):`${date(+from)} – ${date(new Date(days.at(-1)+'T12:00:00'))}`;
  const hours=Array.from({length:24},(_,hour)=>`<span class="clock-label" data-hour="${hour}">${escape(clock(hour,0))}</span>`).join('');
  const grid=`<div class="calendar-shell" tabindex="0" role="region" aria-label="${planMode==='week'?'Week':'Day'} calendar, scroll to see all hours" data-period="${planMode}/${days[0]}"><div class="calendar-grid ${planMode==='week'?'week-grid':'day-grid'}" data-days="${days.length}"><div class="calendar-corner"></div>${days.map(day=>`<button class="calendar-day-head ${day===dayKey(Date.now())?'is-today':''}" data-select-day="${day}"><span class="sr-only">Open </span><span>${escape(date(new Date(day+'T12:00:00'),{weekday:'short'}))}</span><strong>${new Date(day+'T12:00:00').getDate()}</strong><span class="sr-only"> ${escape(date(new Date(day+'T12:00:00'),{month:'long',year:'numeric'}))}</span></button>`).join('')}<div class="calendar-all-label">All day</div>${days.map(day=>`<div class="calendar-all">${shown.filter(e=>e.allDay&&eventOnDay(e,day)).sort((a,b)=>Number(a.showsAsFree)-Number(b.showsAsFree)).map(e=>`<button class="all-day-event ${e.showsAsFree?'event-free':''}" ${openAttr({id:e.id,type:'calendar.event',fields:e})}>${escape(allDayEventText(e))}</button>`).join('')}</div>`).join('')}<div class="calendar-hours">${hours}</div>${days.map(day=>{const list=shown.filter(e=>!e.allDay&&eventOnDay(e,day));return `<div class="calendar-day" role="group" aria-label="${escape(day)}">${layoutEvents(list,day).map(({event:e,start,end,lane,lanes})=>{const states=calendarEventStates(e),cueStates=e.cue?states.filter(s=>s!=='Completed'):[];return `<button class="calendar-event ${e.showsAsFree?'event-free':''} ${e.cue?'event-cue':''} ${e.skipped?'event-skipped':''} ${e.completed?'event-completed':''}" ${openAttr(e.record??{id:e.id,type:'calendar.event',fields:e})} data-grid-start="${start}" data-grid-end="${end}" data-lane="${lane}" data-lanes="${lanes}" aria-label="${escape(calendarEventLabel(e,time))}"><span class="event-time">${escape(time(e.start.dateTime))}</span><strong>${e.completed?'✓ ':''}${escape(e.title)}${cueStates.length?` · ${escape(cueStates.join(' · '))}`:''}</strong><span>${states.length?`${escape(states.join(' · '))} · `:''}${escape(e.calendar)}${e.alsoOn?.length?` +${e.alsoOn.length}`:''}</span>${e.location?`<span>${escape(e.location)}</span>`:''}</button>`;}).join('')}${day===dayKey(Date.now())?`<div class="now-line" role="img" data-now="${new Date().getHours()*60+new Date().getMinutes()}" aria-label="Current time"></div>`:''}</div>`;}).join('')}</div></div>`;
  return {html:section(title,toolbar+errors+grid+(shown.length?'':`<p class="subtle">${query?'No events match your search.':data.unavailable.length?'Some calendars need reconnecting.':'No calendar events in this '+planMode+'.'}</p>`),calendarLink),overrides,overrideWindow};
}
async function plans() {
  const requestView=view,requestQuery=query,requestGeneration=generation,requestPass=renderId;
  const isStale=()=>requestPass!==renderId||requestView!==view||requestQuery!==query||requestGeneration!==generation;
  const [routines,alarms,extras,workoutPlans,calendar] = await Promise.all([...['plan.routine','plan.alarm','plan.extra','health.workoutPlan'].map(records),agenda()]);
  if(calendar===undefined||isStale())return undefined;
  const calendarHTML=calendar.html;
  const all=liveFilter.terms.some(t=>t.field!=='text')?[]:[...routines,...alarms,...extras,...workoutPlans].filter(matches);
  if(!all.length)return calendarHTML;
  const overrides=await resolvePlanOverrides({
    liveFilter,
    hasMatchingRows:all.length>0,
    planDay,
    overrideWindow:calendar.overrideWindow,
    agendaOverrides:calendar.overrides,
    fetchDayOverrides:(day)=>windowRecords('plan.override',{fromDay:day,toDay:day}),
  });
  if(isStale())return undefined;
  const completed=new Set(overrides.filter(r=>fields(r).completed&&r.id.endsWith('|'+planDay)).map(r=>r.id.split('|')[0]));
  const filtered=(rows)=>rows.filter(matches);
  return calendarHTML+(filtered(routines).length ? section('Routines',listHTML(filtered(routines).sort((a,b)=>(fields(a).hour*60+fields(a).minute)-(fields(b).hour*60+fields(b).minute)),r=>completed.has(r.id)?row(r,fields(r).name||'Workout',routineDescription(fields(r)), '', '✓ Completed'):routineRow(r,overrides))) : '')
    +(filtered(alarms).length?section('Alarms',listHTML(filtered(alarms),(r)=>{const f=fields(r);return row(r,f.label||'Alarm','One-off alarm',date(f.fire),time(f.fire));})): '')
    +(filtered(extras).length?section('Day plans',listHTML(filtered(extras),(r)=>{const f=fields(r);const routine=routines.find(r=>r.id===f.seriesID);return row(r,routine?fields(routine).name:'Added routine','Added occurrence',date(f.start),time(f.start));})): '')
    +(filtered(workoutPlans).length?section('Workout plans',listHTML(filtered(workoutPlans),(r)=>{const f=fields(r);return row(r,f.name||f.title||'Workout plan',f.notes||f.note||'', '', '↗');})): '');
}
async function nutrition() {
  const window=healthWindow();
  const [meals,saved]=await Promise.all([windowRecords('food.meal',{from:window.start,to:window.end}),records('food.myFood')]);
  const shown=sortDate(meals.filter(r=>matches(r)&&inPeriod(fields(r).date,window)));viewCount(shown.length,'meals');
  let html=shown.length?listHTML(shown,mealRow):empty('No meals',query?'No meals match your search.':account.shared?(account.consents.health?'No shared meals in this period. Try another date range or ask the owner to sync Banana.':'The owner has not enabled Health sync. Ask them to enable it in Banana.'):(account.consents.health?'Log a meal in Banana and it will appear here.':'Turn on Sync Health in Banana to share your meals and Health data.'));
  if(saved.filter(matches).length)html+=section('Saved foods',listHTML(saved.filter(matches),(r)=>{const f=fields(r);return row(r,f.name||'Saved food',f.servingLabel||'', '',`${num(f.per100g?.calories)} kcal`, 'per 100 g');}));
  const totals=shown.reduce((sum,r)=>{const m=macros(fields(r));for(const k of Object.keys(sum))sum[k]+=m[k];return sum;},{calories:0,proteinGrams:0,carbohydrateGrams:0,fatGrams:0});
  return periodControls()+`<dl class="detail-data">${stat('Logged energy',metric(totals.calories,'kcal'))}${stat('Protein',metric(totals.proteinGrams,'g'))}${stat('Carbohydrates',metric(totals.carbohydrateGrams,'g'))}${stat('Fat',metric(totals.fatGrams,'g'))}</dl>`+html;
}
async function taken() {
  const window=healthWindow();
  const [supplements,doses]=await Promise.all([records('food.supplement'),windowRecords('food.dose',{fromDay:window.days[0],toDay:window.days.at(-1),from:window.start,to:window.end})]);
  const sups=supplements.filter(matches),logs=sortDate(doses.filter(r=>matches(r)&&doseInPeriod(fields(r),window)));viewCount(logs.length,'doses');
  const names=new Map(supplements.map(r=>[r.id,fields(r).name]));
  return periodControls()+(sups.length?section('Supplements & medications',listHTML(sups,r=>{const f=fields(r);return row(r,f.name||'Supplement',[f.dose,human(f.kind)].filter(Boolean).join(' · '),clock(f.hour,f.minute),f.enabled===false?'Off':'On');})):empty('Taken',query?'No entries match your search.':'No supplements or medications in this view.'))
    +(logs.length?section('Dose history',listHTML(logs,r=>{const f=fields(r);return row(r,names.get(f.supplementID)||'Dose',human(f.status),date(f.date),time(f.date));})): '');
}
async function combinedWorkouts(){
  const epoch=generation;
  const summaries=await records('health.workout');
  if(epoch!==generation||!account)return [];
  let data=null,historyError='';
  try{data=account.consents.health?await snapshot():null;}catch(error){historyError=error.message;}
  if(epoch!==generation||!account)return [];
  workoutHistoryError=historyError;
  const ownBundleID=account.preferences?.ownBundleID;
  if(workoutEntriesMemo&&workoutEntriesMemo.summaries===summaries&&workoutEntriesMemo.data===data&&workoutEntriesMemo.ownBundleID===ownBundleID){
    workoutEntries=workoutEntriesMemo.entries;
    return workoutEntries;
  }
  const entries=mergeWorkouts(summaries,data,ownBundleID);
  workoutEntries=entries;
  workoutEntriesMemo={summaries,data,ownBundleID,entries};
  return entries;
}
async function workouts(){
  const pass=renderId,epoch=generation;
  const all=await combinedWorkouts();
  if(pass!==renderId||epoch!==generation)return undefined;
  const window=healthWindow();
  const rows=all.filter(r=>matches(r)&&inPeriod(fields(r).start,window));viewCount(rows.length,'workouts');
  if(!rows.length)return periodControls()+empty(account.shared?'Shared workouts':'Your workouts',query?'No workouts match your search.':account.shared?(account.consents.health?'No shared workouts in this period. Try another date range or ask the owner to sync Banana.':'The owner has not enabled Health sync. Ask them to enable it in Banana.'):(account.consents.health?'Your recordings and Apple Health history appear here after your iPhone syncs.':'Turn on Sync Health in Banana to see your workouts here.'));
  const total=rows.reduce((n,r)=>n+r.fields.durationSeconds,0),recorded=rows.filter(r=>r.summary).length;
  return periodControls()+(workoutHistoryError?`<p class="notice">Apple Health history could not be loaded. Showing available recordings. ${escape(workoutHistoryError)}</p>`:'')+`<div class="workout-readout"><span><strong>${num(rows.length)}</strong> workouts</span><span><strong>${duration(total)}</strong> active time</span><span><strong>${num(recorded)}</strong> with detailed recordings</span></div>`+listHTML(rows,workoutRow);
}
function spark(series, valueKey='value') {
  const a=series.map(x=>Number(x[valueKey])).filter(Number.isFinite);
  if(a.length<2)return '';
  const lo=Math.min(...a), hi=Math.max(...a),range=hi-lo || 1;
  const points=a.map((v,i)=>`${(i/(a.length-1)*300).toFixed(1)},${(55-(v-lo)/range*45).toFixed(1)}`).join(' ');
  return `<svg class="spark" viewBox="0 0 300 65" preserveAspectRatio="none" role="img" aria-label="${escape(`${a.length} readings, from ${num(a[0],1)} to ${num(a.at(-1),1)}`)}"><polyline points="${points}"/></svg>`;
}
async function health() {
  if(!account.consents.health)return empty('Health sync is off',account.shared?'The owner has not enabled Health sync. Ask them to enable it in Banana.':'Turn on Sync Health in Banana on your iPhone to see your trends here.');
  const data=await snapshot();
  if(!data)return empty(account.shared?'Waiting for shared Health data':'Waiting for your iPhone',account.shared?'The owner’s Health snapshot has not synced yet. Ask them to open Banana on their iPhone.':'Your Health snapshot will appear once your iPhone finishes syncing.');
  const window=healthWindow();
  const choices=[...metrics.map(([key,label])=>[key,label]),['nights','Sleep timing & wake-ups'],['variation','Sleep consistency'],...(canView('workouts')?[['workoutLog','Workout log']]:[])];
  const chooser=`<details class="metric-choices"><summary>Choose metrics</summary><div class="metric-options">${choices.map(([key,label])=>`<label><input type="checkbox" data-health-metric="${key}" ${hiddenMetrics.has(key)?'':'checked'}> ${label}</label>`).join('')}</div></details>`;
  const cards=metrics.filter(([key])=>!hiddenMetrics.has(key)).map(([key])=>{
    const record=metricRecord(key,data),{label,unit,trend,latest}=record.fields;
    if(trend.current.value==null&&trend.previous.value==null&&!latest)return '';
    return `<button class="measure metric-button" ${openAttr(record)}><span class="measure-label">${label} · ${trendDays}-day average</span><span class="measure-value">${metric(trend.current.value)} <small>${unit}${trend.isCumulative?'/day':''}</small></span>${latest&&!trend.isCumulative?`<span class="metric-latest">Latest daily value: ${metric(latest.value,unit)} · ${date(latest.date)}</span>`:''}<span class="trend-comparison">${escape(trendComparison(trend,unit))}</span>${trendChartHTML(trend,label,unit)}<span class="chart-caption">${trendCaption(trend)} · Open trend ↗</span></button>`;
  }).join('');
  let html=periodControls()+chooser+(cards?`<div class="measure-grid">${cards}</div>`:empty('No visible readings for these periods','Try another range or change your metric choices.'));
  const showNights=!hiddenMetrics.has('nights'),showVariation=!hiddenMetrics.has('variation');
  if(showNights||showVariation){
    if(!sleepSummaryMemo||sleepSummaryMemo.data!==data||sleepSummaryMemo.window!==window){
      sleepSummaryMemo={data,window,sleep:nights(data,window),variation:undefined};
    }
    const sleep=sleepSummaryMemo.sleep;
    if(showNights)html+=section('Sleep timing & wake-ups',sleep.length?listHTML(sleep.map(n=>({id:String(n.wake),type:'health.night',fields:n})),r=>row(r,'Sleep',`${time(r.fields.bedtime)} – ${time(r.fields.wake)} · ${duration(awakeMinutes(r.fields)*60)} awake`,date(r.fields.wake),duration(r.fields.asleepMinutes*60))):empty('No nights recorded','Detailed nights may cover a shorter history than sleep-duration trends.'));
    if(showVariation){
      if(sleepSummaryMemo.variation===undefined)sleepSummaryMemo.variation=sleepVariation(sleep);
      const v=sleepSummaryMemo.variation;
      html+=section('Sleep consistency',v?`<dl class="detail-data">${stat('Sleep onset spread',duration(v.bedtime*60))}${stat('Wake-time spread',duration(v.wake*60))}${stat('Duration spread',duration(v.duration*60))}</dl><p class="subtle">Across ${v.count} recorded nights in this period.</p>`:'<p class="subtle">Choose a range with at least two recorded nights to compare timing and duration.</p>');
    }
  }
  if(canView('workouts')&&!hiddenMetrics.has('workoutLog')){
    const allWorkouts=await combinedWorkouts();
    if(!healthWorkoutsMemo||healthWorkoutsMemo.entries!==allWorkouts||healthWorkoutsMemo.window!==window){
      healthWorkoutsMemo={entries:allWorkouts,window,rows:allWorkouts.filter(r=>inPeriod(fields(r).start,window))};
    }
    if(healthWorkoutsMemo.rows.length)html+=section('Workouts',listHTML(healthWorkoutsMemo.rows,workoutRow));
  }
  return html;
}
async function podcasts() {
  return podcastsController.render(renderId, generation);
}
const notesPageSize = 30;
let notesPage = 0, notesCursors = [''], notesGeneration;
async function notes() {
  const pass=renderId, epoch=generation;
  if(notesGeneration!==epoch){ notesPage=0; notesCursors=['']; notesGeneration=epoch; }
  const pageIndex=notesPage;
  const filtered=liveFilter.terms.length>0;
  let cursor=notesCursors[pageIndex]??'';
  const rows=[];
  if(!liveFilter.issues.length){
    do{
      const page=await displayRecords('notes.voiceNote',filtered?100:notesPageSize,cursor);
      if(pass!==renderId||epoch!==generation)return undefined;
      rows.push(...(filtered?page.records.filter(matches):page.records));
      cursor=page.next;
    }while(filtered&&cursor!==null&&rows.length<=notesPageSize);
  }
  const next=filtered?rows.length>notesPageSize:cursor!==null&&!liveFilter.issues.length;
  rows.length=Math.min(rows.length,notesPageSize);
  if(next) notesCursors[pageIndex+1]=rows.at(-1).cursor;
  viewCount(filtered||liveFilter.issues.length?rows.length:(account.counts['notes.voiceNote']??rows.length),
            filtered?'notes on this page':'notes');
  const pager=pageIndex||next ? `<nav class="actions" aria-label="Voice note pages">
    ${pageIndex ? '<button class="button" data-notes-page="-1">Previous</button>' : ''}
    ${next ? '<button class="button" data-notes-page="1">Next</button>' : ''}
  </nav>` : '';
  return (rows.length ? listHTML(rows,noteRow) : empty('No voice notes',query?'No notes match your search.':'Capture a voice note in Banana and find it here, with its transcript.'))+pager;
}
const renders={calendars,overview,plans,nutrition,taken,workouts,health,podcasts,notes,sharing:()=>sharing.render(location.hash.split('/')[1]||''),feeds:()=>'<section id="received-feed-controls" aria-label="Connections"></section>'};

async function calendars() {
  const data = await (await request('/app/api/calendars')).json();
  return calendarSettingsHTML(data,escape);
}
async function render(keepContent=false,options={}) {
  if(typeof keepContent==='object'&&keepContent!==null){options=keepContent;keepContent=Boolean(options.keepContent);}
  const focusFallback=options.focusFallback??null;
  const current=generation,selected=view,pass=++renderId;
  const calendarQuery=selected==='calendars' ? $('#calendar-search')?.value ?? '' : '';
  const info=pages[view];
  const focusSnapshot=captureFocus($('#content'),{fallbackSelectors:focusFallback??[]});
  $('#page-title').textContent=view==='overview'?(account.shared?`Shared by ${account.ownerName}`:`Hello${account.name?`, ${account.name.split(' ')[0]}`:''}.`):info.name;
  $('#page-date').hidden=['calendars','sharing','feeds'].includes(view);
  $('#page-date').textContent=date(Date.now(),{weekday:'short',month:'short',day:'numeric'});
  document.title=`Banana · ${info.name}`;
  $('#tools').hidden=['overview','health','calendars','sharing','feeds'].includes(view);
  $('#search').placeholder=filterScope()==='text'?`Search ${info.name.toLowerCase()}`:`Filter ${info.name.toLowerCase()} in your own words…`;
  filterControls();
  $('#navigation').innerHTML=Object.entries(pages).filter(([key])=>canView(key)).map(([key,p],i)=>`<a class="nav-link" href="#${key}" ${view===key?'aria-current="page"':''}><span class="nav-num">${String(i+1).padStart(2,'0')}</span>${p.name}</a>`).join('');
  requestAnimationFrame(()=>revealCurrentPage($('#navigation')));
  $('#content').setAttribute('aria-busy','true');
  if(!keepContent){$('#content').replaceChildren();const status=$('#content-status');if(status)status.textContent='Reading your data…';}
  $('#content').inert=true;
  detailRecords=[];
  try {
    const html=await renders[view]();
    if(pass===renderId && current===generation && selected===view && html!==undefined){ $('#content').innerHTML=html;if(selected==='calendars'&&calendarQuery)filterCalendars($('#content'),calendarQuery);if(selected==='plans')applyCalendarLayout();if(selected==='sharing')sharing.mounted();if(selected==='feeds')receivedFeeds.mount($('#received-feed-controls'),`/app/api/shared/${sharedContext.id}/feeds`,{preview:account.preview,previewManifest:account.feedPreview,sharedAccess:account.feedAccess,sharedTypes:account.allowedTypes,editShareURL:account.previewBack,previewVersion:sharedContext.preview,heading:false,baseHeadingLevel:2}); }
  }catch(e){if(pass===renderId && current===generation && selected===view && account)$('#content').innerHTML=empty('Could not load this view',e.message)+'<button class="button error-action" data-retry>Try again</button>';}
  finally{if(pass===renderId && current===generation && selected===view){const status=$('#content-status');if(status)status.textContent='';$('#content').setAttribute('aria-busy','false');$('#content').inert=false;restoreFocus($('#content'),focusSnapshot);}}
}
function navigate() {
  if(!account)return;
  clearTimeout(searchTimer);
  if($('#search').value!==query){query=$('#search').value;liveFilter=parseFilters(query,filterScope(),filterSources);}
  const next=location.hash.slice(1).split('/')[0];rememberFilters();view=Object.hasOwn(pages,next)&&canView(next)?next:'overview';const kept=filterStates.get(view);query=kept?.query??'';liveFilter=kept?.filter??parseFilters('',filterScope(),filterSources);$('#search').value=query;
  render();
}
let noticeTimer;
function showNotice(text,error=false){
  const el=$('#notice');if(!el)return;
  clearTimeout(noticeTimer);
  el.classList.toggle('error',Boolean(error&&text));
  if(!text){el.textContent='';return;}
  if(el.textContent===text){el.textContent='';noticeTimer=setTimeout(()=>{el.textContent=text;},20);}
  else el.textContent=text;
}
function applyPreferences(next){
  next.preferences??={};
  if(!['miles','kilometers'].includes(next.preferences.distanceUnit)){
    let region='';try{region=new Intl.Locale(navigator.language).maximize().region;}catch{}
    next.preferences.distanceUnit=['US','GB','LR','MM'].includes(region)?'miles':'kilometers';
  }
  return next;
}
function updateAccount() {
  $('#account-email').textContent=account.email;
  $('#sync-time').textContent=account.lastSync?`Last device sync: ${date(account.lastSync)} ${time(account.lastSync)}`:'Waiting for a device sync';
  $('#sync-source-label').textContent=account.shared?'Shared with you':'From your devices';
  $('#share-banner').hidden=!account.shared;
  if(account.shared)$('#share-banner').innerHTML=account.preview?`<p><strong>Guest preview</strong> · What ${escape(account.audience)} ${account.publishedPreview?'can currently access':'will see with these draft permissions'}. No invitation is sent from this preview.</p>${account.canPublish ? '<button class="button" id="share-save-access">Save access</button>' : ''}<a class="button secondary" href="${escape(account.previewBack)}">${account.publishedPreview ? 'Back to sharing' : 'Back to edit'} ↗</a>`:`<p>Shared by <strong>${escape(account.ownerName)}</strong> · Read only${account.expiresOn?` · Access through ${escape(account.expiresOn)} (UTC)`:""}</p><a class="text-button" href="${appHome}">Other shared views ↗</a>`;
  const saveAccess = $('#share-save-access');
  if(saveAccess) saveAccess.onclick = async () => {
    saveAccess.disabled = true;
    try {
      await request(`/app/api/shares/${sharedContext.id}/publish`, { method: 'POST',
        headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ version: account.shareVersion }) });
      location.assign(account.previewBack);
    } catch(error) { saveAccess.disabled = false; showNotice(error.message, true); }
  };

}
function forgetSavedViews() {
  try{for(let i=localStorage.length-1;i>=0;i--){const key=localStorage.key(i);let name=null;try{name=JSON.parse(key)?.[0];}catch{}
    if(key==='banana.plan.mode'||name==='banana.web.view'||name==='banana.health.metrics')localStorage.removeItem(key);}}catch{}
  planMode='day';
}
function signedOut() {
  sharing.clear(); receivedFeeds.clear(); podcastsController.clear();
  hiddenMetrics=new Set();$('#refresh').textContent='Refresh';$('#refresh').removeAttribute('aria-label');
  generation++;detailGeneration++;account=null;filterSources=[];filterSourcesPromise=null;filterSourcesLoaded=false;filterStates.clear();clearTimeout(searchTimer);query='';liveFilter=parseFilters('','text');livePredicate=prepareFilters(liveFilter);cache.clear();pending.clear();windowCache.clear();windowPending.clear();healthSnapshot=null;snapshotPromise=null;clearHealthCaches();detailRecords=[];agendas.clear();workoutEntries=[];workoutEntriesMemo=null;currentWorkout=null;recordingWorker?.terminate();recordingWorker=null;terminatePackedWorkers();
  $('#detail').close();$('#detail-content').replaceChildren();$('#content').replaceChildren();
  showNotice('');const status=$('#content-status');if(status)status.textContent='';const issues=$('#filter-issues');if(issues)issues.replaceChildren();const loginError=$('#login-error');if(loginError)loginError.textContent='';
  $('#workspace').hidden=true;$('#account-controls').hidden=true;$('#login').hidden=false;
  guestHomeSession=null;$('#shared-home').hidden=true;$('#share-banner').hidden=true;$('#share-banner').replaceChildren();
  $('#google-signin').href=`/app/auth/google${sharedContext?`?share=${sharedContext.id}`:''}`;
  $('#login-hint').textContent=sharedContext?'Sign in with the Google account this invitation was sent to.':'Use a Google account connected to Banana or invited to a shared view.';
  if(sharedContext){$('#login-title').textContent='Sign in to view shared data';$('#login-description').hidden=false;$('#login-description').textContent='See the parts of Banana someone chose to share with you. Your access is read-only.';}
  $('.skip').href='#welcome';
}
function showGuestHome(session) {
  signedOut();guestHomeSession=session;$('#login').hidden=true;$('#account-controls').hidden=false;$('#shared-home').hidden=false;
  $('#shared-home').innerHTML=`<main class="shared-landing"><h1>Shared with you</h1><p class="description">Signed in as ${escape(session.email)}. Choose a shared view.</p><div class="shared-views">${session.shares.length?session.shares.map(s=>`<a class="summary" href="/share/${s.id}"><span class="summary-label">${escape(s.owner)}</span><span class="summary-arrow" aria-hidden="true">↗</span><span class="summary-number">Open</span><span class="summary-foot">Read-only access</span></a>`).join(''):empty('No shared views','An invitation will appear here when someone shares with this Google account.')}</div></main>`;
  $('.skip').href='#shared-home';
}
function showAccessUnavailable() {
  signedOut();$('#login').hidden=true;$('#account-controls').hidden=false;$('#shared-home').hidden=false;
  $('#shared-home').innerHTML=`<main class="shared-landing"><h1>Access unavailable</h1><p class="description">Access may have expired, been removed, or belong to another Google account.</p><a class="button" href="/app/auth/google?share=${sharedContext.id}">Switch Google account ↗</a><p><a href="${appHome}">Back to Banana</a></p></main>`;
  $('.skip').href='#shared-home';
}
async function refresh({quiet=false,focusFallback=null}={}) {
  if(guestHomeSession)return boot();
  if(refreshing||(quiet&&!shouldCheckStatus(Date.now(),lastStatusCheck,document.hidden)))return;lastStatusCheck=Date.now();refreshing=true;$('#refresh').disabled=true;
  try {
    let next;
    if(quiet){
      const status=await(await request(dataURL('status'))).json();
      if(!account)return;
      next={...account,...status};
    }else next=applyPreferences(await(await request(dataURL('account'))).json());
    if(!account)return;
    const kind=refreshKind(account,next);
    if(quiet&&kind!=='access'){
      if(kind==='data'){$('#refresh').textContent='Updates available · Refresh';$('#refresh').setAttribute('aria-label','Updates available. Refresh when ready');}
      return;
    }
    if(quiet)next=applyPreferences(await(await request(dataURL('account'))).json());
    if(!account)return;
    account=next;loadMetricPreferences();if(!canView(view)){view="overview";location.hash="overview";}updateAccount();
    generation++;detailGeneration++;terminatePackedWorkers();podcastsController.clear();$('#detail').close();$('#detail-content').replaceChildren();cache.clear();pending.clear();windowCache.clear();windowPending.clear();healthSnapshot=null;snapshotPromise=null;clearHealthCaches();agendas.clear();workoutEntries=[];workoutEntriesMemo=null;filterSources=[];filterSourcesPromise=null;filterSourcesLoaded=false;await render(false,focusFallback?{focusFallback}:{});
    $('#refresh').textContent='Refresh';$('#refresh').removeAttribute('aria-label');
    if(!quiet&&!focusFallback)showNotice(account.shared?'The shared view is up to date.':'Up to date. Changes made in Banana appear here after your devices sync.');
    return true;
  }catch(e){if(!quiet&&account)showNotice(e.message,true);}
  finally{refreshing=false;$('#refresh').disabled=false;}
}

async function showDetail(r) {
  if(!r)return;
  const current=++detailGeneration;const f=fields(r),dialog=$('#detail');
  currentHealthMetric=r.type==='health.metric'?f.key:null;
  currentWorkout=r.type==='workout.entry'?r:null;recordingWorker?.terminate();recordingWorker=null;terminatePackedWorkers('detail');dialog.classList.toggle('workout-detail',r.type==='workout.entry');
  $('#detail-kind').textContent=r.type==='workout.entry'?'WORKOUT':human(r.type.split('.').at(-1)).toUpperCase();
  const heading=(title,sub='')=>`<h2 id="detail-title">${escape(title)}</h2>${sub?`<p class="muted">${escape(sub)}</p>`:''}`;
  let html='';
  if(r.type==='health.metric'){
    const t=f.trend;
    html=heading(f.label)+trendControls()+`<dl class="detail-data">${stat(t.current.kind,metric(t.current.value,f.unit+(t.isCumulative?'/day':'')))}${stat('Preceding period',metric(t.previous.value,f.unit+(t.isCumulative?'/day':'')))}</dl><p>${escape(trendComparison(t,f.unit))}</p>${trendChartHTML(t,f.label,f.unit)}<p class="subtle">${trendCaption(t)}.</p>`;
    if(f.latest&&!t.isCumulative)html+=section('Latest daily reading',listHTML([{type:'health.reading',id:f.key,fields:{...f.latest,label:f.label,unit:f.unit}}],r=>row(r,f.label,'',date(r.fields.date),metric(r.fields.value,f.unit))));
    const bucketRows=(buckets,points,previous)=>listHTML(matchBucketPoints(buckets,points).map(({bucket,points:bucketPoints},i)=>({id:String(i),type:'health.bucket',fields:{...bucket,label:f.label,unit:f.unit,points:bucketPoints,previous}})),r=>row(r,f.label,r.fields.kind,date(r.fields.start)+(trendGrouping==='day'?'':` – ${date(r.fields.end-1)}`),metric(r.fields.value,f.unit)));
    html+=section('Selected period',bucketRows(t.currentBuckets,t.points,false));
    html+=`<details><summary>Preceding-period readings</summary>${bucketRows(t.previousBuckets,t.previousPoints,true)}</details>`;
  }else if(r.type==='health.bucket'){
    html=heading(f.label,`${f.previous?'Preceding period · ':''}${date(f.start)} – ${date(f.end-1)}`)+`<dl class="detail-data">${stat(f.kind,metric(f.value,f.unit))}</dl><p class="subtle">${f.recorded} days recorded.</p>`+listHTML(f.points.map((p,i)=>({id:String(i),type:'health.reading',fields:{...p,label:f.label,unit:f.unit}})),r=>row(r,f.label,'Daily summary',date(r.fields.date),metric(r.fields.value,f.unit)));
  }else if(r.type==='health.reading'){
    html=heading(f.label,date(f.date,{weekday:'long',year:'numeric',month:'long',day:'numeric'}))+`<dl class="detail-data">${stat('Daily value',metric(f.value,f.unit))}</dl>`;
  }else if(r.type==='health.night'){
    html=heading('Sleep',date(f.wake,{weekday:'long',year:'numeric',month:'long',day:'numeric'}))+`<dl class="detail-data">${stat('Asleep',duration(f.asleepMinutes*60))}${stat('Sleep onset',`${date(f.bedtime)} · ${time(f.bedtime)}`)}${stat('Final wake',`${date(f.wake)} · ${time(f.wake)}`)}${stat('Awake within the night',duration(awakeMinutes(f)*60))}</dl>`;
    html+=f.wakes.length?`<h3>Recorded wake-ups</h3>`+listHTML(f.wakes.map((w,i)=>({id:String(i),type:'health.wake',fields:w})),r=>row(r,'Wake-up',`${time(r.fields.start)} – ${time(r.fields.end)}`,date(r.fields.start),duration((r.fields.end-r.fields.start)/1000))):'<p class="subtle">No wake-up records in this night.</p>';
  }else if(r.type==='health.wake'){
    html=heading('Recorded wake-up',`${date(f.start)} · ${time(f.start)} – ${time(f.end)}`)+`<dl class="detail-data">${stat('Duration',duration((f.end-f.start)/1000))}${stat('Steps',f.steps??'—')}</dl>`;
  }else if(r.type==='workout.entry'){
    html=workoutHTML(r,{unit:account.preferences?.distanceUnit,entries:workoutEntries});
  }else if(r.type==='calendar.event'){
    const url=String(f.url||'');const allowed=/^https:\/\/(calendar\.google\.com|www\.google\.com)\//.test(url);
    html=heading(f.title||'Event',[f.calendar,...(f.alsoOn??[]).map(c=>c.calendar)].join(' · '))+`<dl class="detail-data">${stat('When',f.start?.date?f.start.date:`${date(f.start?.dateTime)} · ${time(f.start?.dateTime)} – ${time(f.end?.dateTime)}`)}${f.location?stat('Where',f.location):''}${f.email?stat('Account',[f.email,...(f.alsoOn??[]).map(c=>c.email)].filter((v,i,a)=>a.indexOf(v)===i).join(', ')):''}${f.showsAsFree?stat('Availability','Shows as free'):''}${f.blocksOn?.length?stat('Busy on',f.blocksOn.map(c=>c.calendar).join(', ')):''}${f.response?stat(account.shared?'Calendar account reply':'Your reply',human(f.response)):''}${f.recurring?stat('Repeats','Recurring event'):''}</dl>`+(f.description?`<p class="detail-note">${escape(f.description)}</p>`:'')+(allowed?`<a class="button" href="${escape(url)}" target="_blank" rel="noopener noreferrer">Open in Google Calendar ↗</a>`:'');
    if(f.busyOnly)html+='<p class="subtle">Only occupied time is shared. Event details and calendar accounts are private.</p>';
    const link=(url,label)=>{try{const u=new URL(url);return u.protocol==='https:'?`<a class="text-button" href="${escape(u.href)}" target="_blank" rel="noopener noreferrer">${escape(label)} ↗</a>`:'';}catch{return '';}};
    if(f.joinURL)html+=link(f.joinURL,'Join meeting');
    if(f.organizer)html+=`<p class="subtle">Organized by ${escape(f.organizer.name||f.organizer.email)}</p>`;
    if(f.attendees?.length)html+=`<h3>Guests</h3><ul class="calendar-guests">${f.attendees.map(a=>`<li><span>${escape(a.name||a.email)}${a.name&&a.email?` <small>${escape(a.email)}</small>`:''}</span><span class="muted">${escape(human(a.response))}</span></li>`).join('')}</ul>`;
    if(f.attachments?.length)html+=`<h3>Attachments</h3>${f.attachments.map(a=>link(a.url,a.title)).join(' ')}`;
  }else if(r.type==='food.meal'){
    const m=macros(f);
    html=heading(f.name||(f.items??[]).map(i=>i.name).join(', ')||'Meal',`${date(f.date,{weekday:'long',year:'numeric',month:'long',day:'numeric'})} · ${time(f.date)}`)
      +`<dl class="detail-data">${stat('Energy',`${num(m.calories)} kcal`)}${stat('Protein',`${num(m.proteinGrams,1)} g`)}${stat('Carbohydrates',`${num(m.carbohydrateGrams,1)} g`)}${stat('Fat',`${num(m.fatGrams,1)} g`)}</dl>`
      +`<table class="table"><thead><tr><th>Food</th><th>Serving</th><th>kcal</th></tr></thead><tbody>${(f.items??[]).map(i=>`<tr><td>${escape(i.name)}</td><td>${escape(i.serving|| (i.grams!=null?`${num(i.grams)} g`:''))}</td><td>${escape(num(i.macros?.calories))}</td></tr>`).join('')}</tbody></table>`
      +(f.note?`<p class="detail-note">${escape(f.note)}</p>`:'')
      +(f.photoIDs??[]).map(id=>`<img class="detail-photo" src="${escape(blobURL({type:'food.mealPhoto',id},'v'))}" alt="Photo of this meal" loading="lazy">`).join('');
  }else if(['health.workout','health.history'].includes(r.type)){
    html=heading(f.activity||'Workout',`${date(f.start,{weekday:'long',month:'long',day:'numeric',year:'numeric'})} · ${time(f.start)}`)
      +`<dl class="detail-data">${stat('Duration',duration(r.type==='health.history'?f.duration:activeDuration(f)))}${stat('Energy',metric(f.totalEnergy??f.energyKcal,'kcal'))}${stat('Distance',(f.totalDistance??f.distanceMeters)==null?'—':`${num((f.totalDistance??f.distanceMeters)/1000,2)} km`)}${stat('Average heart rate',metric(f.avgHeartRate,'bpm'))}</dl>`;
    if(f.heartRateSeries?.length)html+=`<h3>Heart rate</h3>${spark(f.heartRateSeries,'bpm')}<p class="chart-caption">Recorded heart rate during this session</p>`;
    if(f.laps?.length)html+=`<h3>Laps</h3><p class="body-copy">${num(f.laps.length)} laps${f.poolLengthMeters?` · ${num(f.poolLengthMeters)} m pool`:''}</p>`;
    if(f.distanceSplits?.length)html+=`<h3>Distance splits</h3><table class="table"><thead><tr><th>Split</th><th>Details</th></tr></thead><tbody>${f.distanceSplits.map((s,i)=>`<tr><td>${i+1}</td><td>${escape(`${num(s.distanceMeters/1000,2)} km · ${duration(s.duration)}`)}</td></tr>`).join('')}</tbody></table>`;
  }else if(r.type==='notes.voiceNote'){
    html=heading(human(f.kind)||'Voice note',`${date(f.createdAt,{month:'long',day:'numeric',year:'numeric'})} · ${time(f.createdAt)}`)
      +`<p class="detail-note">${escape(f.transcript||(account.shared?'No shared transcript is available yet. Transcription happens on the owner’s device.':'No transcript yet. Transcription happens on your device.'))}</p>`
      +(f.context?`<p class="body-copy">${escape([f.context.podcastTitle,f.context.episodeTitle].filter(Boolean).join(' · '))}</p>`:'')
      +(f.audio?.$blob?`<audio controls preload="none" src="${escape(blobURL(r,'audio'))}"></audio>`:'');
  }else if(r.type==='podcast.transcript'){
    html=heading('Episode transcript',human(f.source))+'<div id="transcript-body" class="body-copy"><p class="loading" role="status">Opening transcript…</p></div>';
  }else if(r.type==='podcast.listen'){
    html=heading(f.episodeTitle||'Listening session',f.podcastTitle||'')+`<dl class="detail-data">${stat('Listened',`${date(f.date)} · ${time(f.date)}`)}${stat('Duration',f.endedAt?duration((f.endedAt-f.date)/1000):'In progress')}${f.place?stat('Place',f.place):''}</dl>`;
    if(f.episodeID && cache.has('podcast.transcript')){
      const t=cache.get('podcast.transcript').find(t=>t.id===f.episodeID);
      if(t)html+=`<button class="button" data-transcript-action ${openAttr(t)}>Read transcript ↗</button>`;
    }
  }else if(r.type==='podcast.progress'){
    html=heading('Episode progress')+`<dl class="detail-data">${stat('Position',duration(f.position))}${stat('Status',f.completed?'Finished':'In progress')}${stat('Updated',date(f.updatedAt))}</dl>`;
  }else if(r.type==='podcast.show'){
    html=heading(f.title||'Podcast',f.author||'')+`<p class="body-copy">Your show is in your Banana library.</p>`;
  }else if(r.type==='plan.routine'){
    html=heading(f.name||'Routine',routineDescription(f))+`<dl class="detail-data">${stat('Time',clock(f.hour,f.minute))}${stat('Status',f.enabled===false?'Off':'On')}${stat('Duration',f.durationMinutes?`${num(f.durationMinutes)} min`:'—')}${stat('Days',days(f.weekdays))}</dl>`;
  }else if(r.type==='plan.alarm'){
    html=heading(f.label||'Alarm')+`<dl class="detail-data">${stat('Rings',`${date(f.fire)} · ${time(f.fire)}`)}</dl>`;
  }else if(r.type==='plan.extra'){
    const routine=(cache.get('plan.routine')??[]).find(r=>r.id===f.seriesID);html=heading(routine?fields(routine).name:'Added routine','Added occurrence')+`<dl class="detail-data">${stat('When',`${date(f.start)} · ${time(f.start)}`)}</dl>`;
  }else if(r.type==='food.myFood'){
    const m=f.per100g??{};
    html=heading(f.name||'Saved food',f.servingLabel||'')+`<p class="subtle">Nutrition per 100 g</p><dl class="detail-data">${stat('Energy',metric(m.calories,'kcal'))}${stat('Protein',metric(m.proteinGrams,'g'))}${stat('Carbohydrates',metric(m.carbohydrateGrams,'g'))}${stat('Fat',metric(m.fatGrams,'g'))}${stat('Serving',metric(f.servingGrams,'g'))}</dl>`;
  }else if(r.type==='health.workoutPlan'){
    html=heading(f.title||'Workout plan',`${num(f.targetMinutes)} min · ${human(f.focus)}`)+(f.rationale?`<p class="detail-note">${escape(f.rationale)}</p>`:'')+`<table class="table"><thead><tr><th>Exercise</th><th>Sets</th><th>Reps / time</th></tr></thead><tbody>${(f.exercises??[]).map(e=>`<tr><td>${escape(human(e.exerciseID))}</td><td>${escape(e.sets)}</td><td>${escape(e.reps!=null?`${e.reps} reps`:e.durationSeconds!=null?`${e.durationSeconds} sec`:'—')}</td></tr>`).join('')}</tbody></table>`;
  }else if(r.type==='food.dose'){
    const supplement=(cache.get('food.supplement')??[]).find(s=>s.id===f.supplementID),name=supplement?fields(supplement).name:'Dose';
    html=heading(name,human(f.status))+`<dl class="detail-data">${stat('Logged',`${date(f.date)} · ${time(f.date)}`)}${f.day?stat('Counts for day',String(f.day).replace(/^(\d{4})(\d{2})(\d{2})$/,'$1-$2-$3')):''}${supplement?stat('Dose',fields(supplement).dose||'—'):''}</dl>`;
  }else if(r.type==='food.supplement'){
    html=heading(f.name||'Supplement',human(f.kind))+`<dl class="detail-data">${stat('Dose',f.dose||'—')}${stat('Time',clock(f.hour,f.minute))}</dl>`+(f.note?`<p class="detail-note">${escape(f.note)}</p>`:'');
    const w=healthWindow(),loadedDoses=windowCache.get(windowKey('food.dose',{fromDay:w.days[0],toDay:w.days.at(-1),from:w.start,to:w.end}))??cache.get('food.dose')??[];
    const logs=loadedDoses.filter(d=>fields(d).supplementID===r.id).sort((a,b)=>String(fields(b).day).localeCompare(String(fields(a).day)));
    if(f.ingredients?.length)html+=`<h3>Ingredients</h3><ul>${f.ingredients.map(i=>`<li>${escape(i)}</li>`).join('')}</ul>`;
    if(logs.length)html+=`<h3>Recent doses</h3>`+listHTML(logs.slice(0,30),d=>row(d,human(fields(d).status),fields(d).day||'',date(fields(d).date),time(fields(d).date)));
  }else{
    html=heading(f.name||f.title||human(r.type.split('.').at(-1)))+(f.note||f.notes?`<p class="detail-note">${escape(f.note||f.notes)}</p>`:'');
    html+=`<dl class="detail-data">${Object.entries(f).filter(([k,v])=>!['id','name','title','note','notes'].includes(k)&&v!=null&&['string','number','boolean'].includes(typeof v)).map(([k,v])=>stat(human(k),typeof v==='boolean'?(v?'Yes':'No'):v)).join('')}</dl>`;
  }
  const wasOpen=dialog.open;
  $('#detail-content').innerHTML=html;
  if(!wasOpen){
    dialog.showModal();
  }else{
    const title=$('#detail-content h2');
    if(title){title.setAttribute('tabindex','-1');title.focus();}
    else $('#close-detail')?.focus();
  }
  if(r.type==='podcast.transcript'){
    try{
      const data=await packed(r,'body',false,'detail');
      if(current!==detailGeneration || !account)return;
      const text=data.text || (data.segments??[]).map(s=>s.text||'').join('\n\n') || (data.words??[]).map(w=>w.text||w.word||'').join(' ');
      const body=$('#transcript-body');if(body)body.textContent=text||'The transcript has no readable text yet.';
    }catch(e){if(current===detailGeneration && $('#transcript-body'))$('#transcript-body').textContent=e.message;}
  }else if(r.type==='podcast.listen' && f.episodeID && !cache.has('podcast.transcript') && (account.counts?.['podcast.transcript']??0)>0){
    const epoch=generation;
    try{
      const transcripts=await records('podcast.transcript');
      if(current!==detailGeneration || epoch!==generation || !account)return;
      const t=transcripts.find(item=>item.id===f.episodeID);
      const content=$('#detail-content');
      if(t && content && !content.querySelector('[data-transcript-action]')){
        content.insertAdjacentHTML('beforeend',`<button class="button" data-transcript-action ${openAttr(t)}>Read transcript ↗</button>`);
      }
    }catch{}
  }
}

async function changeTrend(event){
  const control=event.target.closest('[data-trend-range],[data-trend-group],[data-trend-through],[data-trend-step],[data-trend-latest]');
  if(!control)return;
  if(event.type==='click'&&control.tagName!=='BUTTON')return;
  if(event.type==='change'&&control.tagName==='BUTTON')return;
  if(control.hasAttribute('data-trend-range'))trendDays=Number(control.value);
  if(control.hasAttribute('data-trend-group'))trendGrouping=control.value;
  if(control.hasAttribute('data-trend-through')){if(!control.value||!control.checkValidity())return;trendThrough=control.value;}
  if(control.hasAttribute('data-trend-step'))trendThrough=stepDay(trendThrough,Number(control.dataset.trendStep)*trendDays);
  if(control.hasAttribute('data-trend-latest'))trendThrough=stepDay(dayKey(Date.now()),-1);
  trendThrough=stepDay(activeTrendSpans().current.endDay,-1);
  saveViewPreferences();
  const key=currentHealthMetric,inDialog=Boolean(control.closest('#detail'));
  const attribute=[...control.attributes].find(a=>a.name.startsWith('data-trend-'))?.name;
  await render();
  if(key&&$('#detail').open)await showDetail(metricRecord(key));
  const mount=inDialog?$('#detail-content'):$('#content');mount.querySelector('['+attribute+']')?.focus();
}
for(const mount of [$('#content'),$('#detail-content')]){
  mount.addEventListener('change',changeTrend);mount.addEventListener('click',changeTrend);
}
$('#content').addEventListener('click',(e)=>{
  if(e.target.closest('[data-retry]')){
    const fallback=view==='calendars'?['#calendar-search','[data-calendar-choice]:enabled','[data-retry]','#page-title']:['#page-title'];
    render(false,{focusFallback:fallback});return;
  }
  const notesStep=e.target.closest('[data-notes-page]');
  if(view==='notes'&&notesStep){ notesPage+=Number(notesStep.dataset.notesPage); render(); return; }
  if(view==='sharing'){sharing.click(e.target).catch(error=>showNotice(error.message,true));return;}
  const healthModeButton=e.target.closest('[data-health-mode]');if(healthModeButton){healthMode=healthModeButton.dataset.healthMode;saveViewPreferences();render().then(()=>document.querySelector(`[data-health-mode="${healthMode}"]`)?.focus());return;}
  const healthStep=e.target.closest('[data-health-step]');if(healthStep){const step=healthStep.dataset.healthStep;healthDay=stepDay(healthDay,Number(step)*(healthMode==='week'?7:1));saveViewPreferences();render().then(()=>document.querySelector(`[data-health-step="${step}"]`)?.focus());return;}
  if(e.target.closest('[data-health-today]')){healthDay=dayKey(Date.now());saveViewPreferences();render().then(()=>document.querySelector('[data-health-today]')?.focus());return;}
  const open=e.target.closest('[data-open]');if(open){showDetail(detailRecords[Number(open.dataset.open)]);return;}
  const mode=e.target.closest('[data-plan-mode]');if(mode){saveCalendarScroll();planMode=mode.dataset.planMode;try{localStorage.setItem('banana.plan.mode',planMode);}catch{}render();return;}
  const selected=e.target.closest('[data-select-day]');if(selected){saveCalendarScroll();planDay=selected.dataset.selectDay;planMode='day';render();return;}
  const day=e.target.closest('[data-plan-day]');if(day){saveCalendarScroll();planDay=day.dataset.planDay;render();return;}
  const podcastStep=e.target.closest('[data-podcast-page]');if(view==='podcasts'&&podcastStep){podcastsController.stepPage(Number(podcastStep.dataset.podcastPage));return;}
  const tab=e.target.closest('[data-podcast-tab]');if(tab){podcastsController.switchTab(tab.dataset.podcastTab);return;}

});
$('#content').addEventListener('change',async e=>{
  if(e.target.id==='health-day'&&/^\d{4}-\d{2}-\d{2}$/.test(e.target.value)){healthDay=e.target.value;saveViewPreferences();await render();$('#health-day')?.focus();}
  const input=e.target.closest('[data-health-metric]');if(!input)return;
  const key=input.dataset.healthMetric;input.checked?hiddenMetrics.delete(key):hiddenMetrics.add(key);
  try{localStorage.setItem(metricPreferenceKey(),JSON.stringify([...hiddenMetrics]));}catch{showNotice('Metric choices apply for this visit. This browser could not save them.',true);}
  await render();const chooser=$('.metric-choices');if(chooser)chooser.open=true;document.querySelector(`[data-health-metric="${key}"]`)?.focus();
});
$('#content').addEventListener('change',async e => {
  const input=e.target.closest('[data-calendar-choice]');if(!input)return;
  const owner=account.email;
  const current=()=>view==='calendars' && account?.email===owner && !account.shared;
  await saveCalendarSetting(input, {
    root:$('#content'), request, render, current, notice:showNotice,
    update:async focusFallback=>{
      agendas.clear();
      if(current())return refresh({focusFallback});
    },
  });
});
$('#content').addEventListener('change',(e)=>{if(view==='sharing'&&sharing.change(e.target))return;if(e.target.id==='plan-day'&&/^\d{4}-\d{2}-\d{2}$/.test(e.target.value)){planDay=e.target.value;render();}});
$('#content').addEventListener('input',e=>{
  if(view==='sharing')sharing.change(e.target);
  if(view==='calendars'&&e.target.id==='calendar-search')filterCalendars($('#content'),e.target.value);
});
$('#content').addEventListener('keydown',e=>{if(e.key==='Escape'&&isDialogOpen(document))return;if(view==='sharing')sharing.keydown(e);});
$('#detail-content').addEventListener('click',async(e)=>{
  const target=e.target.closest('[data-open]');if(target){showDetail(detailRecords[Number(target.dataset.open)]);return;}
  const button=e.target.closest('[data-load-recording]');if(!button||!currentWorkout?.summary)return;
  const current=detailGeneration,r=currentWorkout;button.disabled=true;button.textContent='Loading recording…';
  try{
    const buffer=await(await request(blobURL({type:'health.workout',id:r.summary.id},'samples'))).arrayBuffer();
    if(current!==detailGeneration)return;
    const data=await new Promise((resolve,reject)=>{const worker=recordingWorker=new Worker(new URL('./recording-worker.js',import.meta.url),{type:'module'});worker.onmessage=({data})=>{worker.terminate();recordingWorker=null;data.error?reject(new Error(data.error)):resolve(data.result);};worker.onerror=()=>{worker.terminate();recordingWorker=null;reject(new Error('Could not read this recording. Please try again.'));};worker.postMessage(buffer,[buffer]);});
    if(current!==detailGeneration||!$('#recording-content'))return;
    $('#recording-content').innerHTML=recordingHTML(data,account.preferences?.distanceUnit);button.remove();
  }catch(error){if(current===detailGeneration){button.disabled=false;button.textContent='Try loading again';const content=$('#recording-content');if(content)content.textContent=error.message;}}
});
$('#close-detail').addEventListener('click',()=>$('#detail').close());
$('#detail').addEventListener('close',()=>{detailGeneration++;currentHealthMetric=null;currentWorkout=null;recordingWorker?.terminate();recordingWorker=null;terminatePackedWorkers('detail');$('#detail-content').replaceChildren();});
$('#detail').addEventListener('click',(e)=>{if(e.target===$('#detail')){const b=$('#detail').getBoundingClientRect();if(e.clientX<b.left||e.clientX>b.right||e.clientY<b.top||e.clientY>b.bottom)$('#detail').close();}});
$('#refresh').addEventListener('click',()=>refresh());
$('#signout').addEventListener('click',async()=>{try{await request('/app/auth/logout',{method:'POST'});forgetSavedViews();signedOut();}catch(e){if(account)showNotice(e.message,true);}});
document.addEventListener('error',(e)=>{const img=e.target;if(img instanceof HTMLImageElement&&img.closest('.meal-thumbnail')){const holder=img.parentElement;holder.textContent='Photo pending';holder.classList.add('photo-pending');}},true);
let searchTimer;
$('#search').addEventListener('input',event=>{
  clearTimeout(searchTimer);if(event.isComposing)return;
  searchTimer=setTimeout(()=>{query=$('#search').value;updateFilter(parseFilters(query,filterScope(),filterSources));},200);
});
$('#search').addEventListener('compositionend',()=>{clearTimeout(searchTimer);searchTimer=setTimeout(()=>{query=$('#search').value;updateFilter(parseFilters(query,filterScope(),filterSources));},200);});
$('#live-filters').addEventListener('click',event=>{
  const remove=event.target.closest('[data-remove-filter]'),edit=event.target.closest('[data-edit-filter]');
  if(remove){
    const index=Number(remove.dataset.removeFilter);
    liveFilter.terms.splice(index,1);query='';$('#search').value='';clearTimeout(searchTimer);updateFilter(liveFilter);
    const nextIndex=Math.min(index,liveFilter.terms.length-1);
    const nextTarget=nextIndex>=0?$(`#live-filters [data-edit-filter="${nextIndex}"]`):$('#search');
    nextTarget?.focus();
    return;
  }
  if(edit){
    const i=Number(edit.dataset.editFilter),term=liveFilter.terms[i];
    const initialValue=term.value,initialLabel=term.label;
    const options=term.field==='date'?Object.entries(dateLabels):term.field==='calendar'?calendarFilterOptions(filterSources):['archived','unread','starred','allDay'].includes(term.field)?[['true','Yes'],['false','No']]:term.field==='kind'&&view==='workouts'?['strength','running','walking','cycling','swimming','yoga'].map(v=>[v,v]):null;
    const input=document.createElement(options?'select':'input');input.className='filter-inline-editor';input.setAttribute('aria-label','Edit '+filterTitle(term));if(term.field==='duration'){input.type='number';input.min='0';}
    if(options){for(const [value,label]of options){const o=document.createElement('option');o.value=value;o.textContent=label;input.append(o);}input.value=term.value;}
    else input.value=term.value;
    edit.replaceWith(input);input.focus();
    let editTimer,finished=false;
    const commit=()=>{if(!input.value.trim()||!input.checkValidity()||term.value===input.value)return;term.value=input.value;delete term.label;if(term.field==='calendar')term.label=input.selectedOptions[0]?.textContent;query='';$('#search').value='';clearTimeout(searchTimer);updateFilter(liveFilter);};
    const finishEditor=({cancel=false,restoreFocus:shouldRestore=false}={})=>{
      if(finished)return;
      finished=true;
      clearTimeout(editTimer);
      if(cancel){
        const changed=term.value!==initialValue||term.label!==initialLabel;
        term.value=initialValue;
        if(initialLabel===undefined)delete term.label;else term.label=initialLabel;
        if(changed)updateFilter(liveFilter);
      }else{
        commit();
      }
      filterControls(true);
      if(shouldRestore){
        ($(`#live-filters [data-edit-filter="${i}"]`)??$('#live-filters [data-edit-filter]')??$('#search'))?.focus();
      }
    };
    input.addEventListener('keydown',e=>{
      if(e.key==='Enter'){e.preventDefault();finishEditor({cancel:false,restoreFocus:true});}
      else if(e.key==='Escape'){e.preventDefault();finishEditor({cancel:true,restoreFocus:true});}
    });
    if(options)input.addEventListener('change',()=>{finishEditor({cancel:false,restoreFocus:true});});
    else input.addEventListener('input',()=>{clearTimeout(editTimer);editTimer=setTimeout(commit,150);});
    input.addEventListener('blur',()=>{finishEditor({cancel:false,restoreFocus:false});});
  }
});
window.addEventListener('hashchange',navigate);
window.addEventListener('pageshow',(e)=>{if(e.persisted)location.reload();});
document.addEventListener('visibilitychange',()=>{if(!document.hidden&&account)refresh({quiet:true});});
setInterval(()=>{if(!document.hidden&&account)refresh({quiet:true});},STATUS_INTERVAL_MS);

async function boot(){
  try{
    account=applyPreferences(await(await request(dataURL('account'))).json());lastStatusCheck=Date.now();
    guestHomeSession=null;$('#shared-home').hidden=true;
    const loginError=$('#login-error');if(loginError)loginError.textContent='';
    $('#login').hidden=true;$('#workspace').hidden=false;$('#account-controls').hidden=false;$('.skip').href='#main';
    loadMetricPreferences();loadViewPreferences();updateAccount();navigate();
  }catch(e){
    if(e.status===403){
      if(sharedContext)return;
      try{const session=await(await request('/app/api/session')).json();if(session.kind==='guest'){showGuestHome(session);return;}}catch{}
    }
    signedOut();
    const url=new URL(location.href),error=url.searchParams.get('error');
    const messages={expired:'That sign-in expired. Please try again.',cancelled:'Sign-in cancelled. You can try again when you’re ready.',refused:'Google could not complete that sign-in. Please try again.',unavailable:'Sign-in is temporarily unavailable. Please try again.',no_account:'Use a Google account connected to Banana or invited to a shared view.'};
    const msg=(error || e.message!=='Sign in again to open your space.')?(messages[error]||e.message):'';
    const loginError=$('#login-error');
    if(loginError&&msg){loginError.textContent=msg;}
    if(error){url.searchParams.delete('error');history.replaceState(null,'',url.pathname+url.search+url.hash);}
  }
}
boot();
