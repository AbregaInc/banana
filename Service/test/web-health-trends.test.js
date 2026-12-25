import test from 'node:test';
import assert from 'node:assert/strict';
import {healthTrend,trendSpans,trendChartHTML,matchBucketPoints} from '../public/app/assets/health-trends.js';
import {stepDay} from '../public/app/assets/plan-model.js';
const swift=key=>(+new Date(key+'T00:00:00'))/1000-978307200;
const data=(key,values)=>({trends:{[key]:values.map(([date,value])=>({date:swift(date),value}))}});
const options={through:'2026-11-02',today:'2026-11-03',days:90,group:'day'};
test('range and grouping are independent; preceding equal range excludes today across DST',()=>{
  const span=trendSpans('2026-11-03',90,'2026-11-03');
  assert.equal(span.current.endDay,'2026-11-03');assert.equal(span.current.days.length,90);
  assert.equal(span.previous.end,span.current.start);assert.equal(span.previous.days.length,90);
  const series=data('hrv',Array.from({length:180},(_,i)=>[stepDay(span.previous.startDay,i),40+i/10]));
  const day=healthTrend(series,'hrv',options),week=healthTrend(series,'hrv',{...options,group:'week'}),month=healthTrend(series,'hrv',{...options,group:'month'});
  assert.equal(day.currentBuckets.length,90);assert.equal(week.currentBuckets.length,13);assert.equal(month.currentBuckets.length,4);
  assert.deepEqual(day.windows,month.windows);assert.deepEqual(day.current,month.current);
  assert.deepEqual(day.previous,week.previous);
  assert.equal(month.currentBuckets.at(-1).endDay,'2026-11-03');
  assert.equal(month.currentBuckets[1].startDay,'2026-09-01');
});
test('native cumulative parity: daily averages count gaps after first reading, never before it',()=>{
  const t=healthTrend(data('steps',[['2026-10-29',100],['2026-11-01',300],['2026-11-03',9999]]),'steps',{...options,days:7});
  assert.equal(t.current.value,400/5);assert.equal(t.current.recorded,2);assert.equal(t.previous.value,null);
  assert.equal(t.currentBuckets[0].value,null);assert.equal(t.currentBuckets[3].value,0);
});
test('sampled metrics leave gaps unknown and comparisons handle zero/missing safely',()=>{
  const t=healthTrend(data('hrv',[['2026-10-20',0],['2026-10-30',60],['2026-11-01',40]]),'hrv',{...options,days:7});
  assert.equal(t.current.value,50);assert.equal(t.previous.value,0);assert.equal(t.change,null);
  assert.equal(t.currentBuckets[0].value,null);
  assert.equal(healthTrend({trends:{}},'hrv',options).current.value,null);
});
test('calendar-month grouping handles leap days and partial edge months',()=>{
  const o={through:'2024-03-02',today:'2024-03-03',days:30,group:'month'};
  const t=healthTrend(data('hrv',[['2024-02-03',30],['2024-02-29',50],['2024-03-01',60]]),'hrv',o);
  assert.deepEqual(t.currentBuckets.map(p=>[p.startDay,p.endDay,p.length]),[['2024-02-02','2024-03-01',28],['2024-03-01','2024-03-03',2]]);
  assert.equal(t.currentBuckets[0].value,40);assert.equal(t.currentBuckets[1].value,60);
});
test('ghost traces use a shared scale, include lone points, and escape labels',()=>{
  const t=healthTrend(data('hrv',[['2026-10-20',20],['2026-10-30',60]]),'hrv',{...options,days:7});
  const html=trendChartHTML(t,'<script>','ms');
  assert.match(html,/trend-previous/);assert.match(html,/trend-current/);assert.match(html,/<circle/);
  assert.ok(!html.includes('<script>'));assert.match(html,/&#60;script/);
  const ys=[...html.matchAll(/cy="([\d.]+)"/g)].map(m=>+m[1]);assert.ok(ys[0]>ys[1]);
});
test('snapshot index normalizes and sorts each metric series once per snapshot and invalidates on replacement',()=>{
  let reads=0;
  const rawDate=swift('2026-10-30');
  const tracked={value:65};
  Object.defineProperty(tracked,'date',{enumerable:true,get(){reads++;return rawDate;}});
  const snapshot={trends:{hrv:[tracked,{date:swift('2026-10-28'),value:55}]}};
  const first=healthTrend(snapshot,'hrv',{...options,days:7,group:'day'});
  const second=healthTrend(snapshot,'hrv',{...options,days:30,group:'week'});
  const third=healthTrend(snapshot,'hrv',{...options,days:90,group:'month'});
  assert.equal(reads,1);
  assert.equal(first.current.value,60);
  assert.equal(second.current.value,60);
  assert.equal(third.current.value,60);
  snapshot.trends.hrv=[{date:swift('2026-10-30'),value:80}];
  assert.equal(healthTrend(snapshot,'hrv',{...options,days:7,group:'day'}).current.value,80);
});
test('unit factor conversion never mutates cached raw snapshot points',()=>{
  const snapshot=data('bodyMassKg',[['2026-10-29',70],['2026-10-31',80]]);
  const imperial=healthTrend(snapshot,'bodyMassKg',{...options,days:7,factor:2.2046226});
  const metricResult=healthTrend(snapshot,'bodyMassKg',{...options,days:7,factor:1});
  assert.equal(imperial.current.value,(70*2.2046226+80*2.2046226)/2);
  assert.equal(metricResult.current.value,75);
  assert.deepEqual(metricResult.points.map(p=>p.value),[70,80]);
  assert.deepEqual(snapshot.trends.bodyMassKg.map(p=>p.value),[70,80]);
});
test('shared trendSpans windows and day/week/month groupings preserve exact bucket boundaries and multi-sample day counts',()=>{
  const windowsA=trendSpans('2026-11-02',90,'2026-11-03');
  const windowsB=trendSpans('2026-11-02',90,'2026-11-03');
  assert.equal(windowsA,windowsB);
  const series={trends:{
    steps:[
      {date:swift('2026-08-10')+3600,value:1200},
      {date:swift('2026-08-10')+7200,value:800},
      {date:swift('2026-09-15'),value:4000},
      {date:swift('2026-11-01')+3600,value:3000},
      {date:swift('2026-11-01')+10800,value:2000},
    ],
    hrv:[
      {date:swift('2026-08-10')+3600,value:50},
      {date:swift('2026-08-10')+7200,value:70},
      {date:swift('2026-11-01')+3600,value:40},
      {date:swift('2026-11-01')+10800,value:80},
    ],
  }};
  for(const key of ['steps','hrv']){
    const day=healthTrend(series,key,{...options,group:'day',windows:windowsA});
    const week=healthTrend(series,key,{...options,group:'week',windows:windowsA});
    const month=healthTrend(series,key,{...options,group:'month',windows:windowsA});
    assert.equal(day.windows,windowsA);
    assert.deepEqual(day.current,week.current);
    assert.deepEqual(day.current,month.current);
    assert.deepEqual(day.previous,week.previous);
    assert.deepEqual(day.points,month.points);
  }
  const hrvDay=healthTrend(series,'hrv',{...options,group:'day',windows:windowsA});
  assert.equal(hrvDay.current.recorded,2);
  assert.equal(hrvDay.current.denominator,4);
  assert.equal(hrvDay.current.value,60);
  const stepsDay=healthTrend(series,'steps',{...options,group:'day',windows:windowsA});
  assert.equal(stepsDay.current.recorded,3);
  assert.equal(stepsDay.currentBuckets.find(b=>b.startDay==='2026-08-09').value,null);
  assert.equal(stepsDay.currentBuckets.find(b=>b.startDay==='2026-08-10').value,2000);
  assert.equal(stepsDay.currentBuckets.find(b=>b.startDay==='2026-08-11').value,0);
});
test('matchBucketPoints matches naive filter across day, week, and month buckets including zero and multi-reading buckets',()=>{
  const series={trends:{
    steps:[
      {date:swift('2026-10-20'),value:500},
      {date:swift('2026-10-29')+3600,value:100},
      {date:swift('2026-10-29')+7200,value:200},
      {date:swift('2026-11-01'),value:300},
    ],
    hrv:[
      {date:swift('2026-10-20'),value:45},
      {date:swift('2026-10-29')+3600,value:50},
      {date:swift('2026-10-29')+7200,value:70},
      {date:swift('2026-11-01'),value:60},
    ],
  }};
  const naive=(buckets,points)=>buckets.filter(b=>b.value!=null).map(bucket=>({bucket,points:points.filter(p=>p.date>=bucket.start&&p.date<bucket.end)}));
  for(const key of ['steps','hrv']){
    for(const group of ['day','week','month']){
      const t=healthTrend(series,key,{...options,days:30,group});
      assert.deepEqual(matchBucketPoints(t.currentBuckets,t.points),naive(t.currentBuckets,t.points));
      assert.deepEqual(matchBucketPoints(t.previousBuckets,t.previousPoints),naive(t.previousBuckets,t.previousPoints));
    }
  }
});
