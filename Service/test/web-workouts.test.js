import test from 'node:test';
import assert from 'node:assert/strict';
import {mergeWorkouts,activeSeconds,lapRows,distanceSplits,decodeRecording,swiftMillis} from '../public/app/assets/workout-model.js';
import {workoutHTML,recordingHTML} from '../public/app/assets/workout-view.js';
const start=Date.UTC(2026,9,20,8),swift=ms=>ms/1000-978307200;
const summary=(id='s',extra={})=>({id,type:'health.workout',fields:{activity:'Outdoor run',start,end:start+3600000,totalDistance:8000,...extra}});
const health=(id='h',extra={})=>({id,activity:'Outdoor run',start:swift(start+30000),end:swift(start+3600000),duration:3500,distanceMeters:8100,source:'Apple Watch',...extra});

test('native WorkoutEntry parity: summaries pair with Health within 90 seconds; Health-only history appears and copies collapse',()=>{
  const payload={workouts:[health(),health('whoop',{source:'WHOOP',distanceMeters:null}),health('old',{start:swift(start-86400000),end:swift(start-82800000)})]};
  const entries=mergeWorkouts([summary()],payload);
  assert.equal(entries.length,2);assert.equal(entries[0].summary.id,'s');assert.equal(entries[0].health.id,'h');
  assert.equal(entries[0].fields.totalDistance,8100);assert.equal(entries[0].fields.durationSeconds,3500);assert.equal(entries[1].summary,null);
});
test('native WorkoutEntry parity: hidden Health records are removed before pairing and 90 seconds is a strict boundary',()=>{
  const entries=mergeWorkouts([summary()],{hiddenWorkoutIDs:['hidden'],workouts:[health('hidden'),health('boundary',{start:swift(start+90000)})]});
  assert.equal(entries.length,2);assert.equal(entries.find(e=>e.summary)?.health,null);
  assert.equal(swiftMillis(swift(start)),start);
});
test('native WorkoutSourcePreference parity: recorder beats WHOOP/Strava, completeness breaks ties, id breaks final ties',()=>{
  const rows=mergeWorkouts([],{workouts:[health('z',{source:'WHOOP'}),health('x',{source:'Strava'}),health('b',{source:'Apple Watch',avgHeartRate:130}),health('a',{source:'Apple Watch',avgHeartRate:130})]});
  assert.equal(rows.length,1);assert.equal(rows[0].health.id,'a');
});
test('native WorkoutPauses parity: saved pause offsets are seconds, not dates or milliseconds',()=>{
  assert.equal(activeSeconds({start,end:start+3600000,pauses:[{start:100,end:160},{start:500,end:620}]}),3420);
});
test('native WorkoutSplits parity: lap strokes are deltas of cumulative counts and missing/reset counters stay unknown',()=>{
  const laps=[{number:1,duration:30},{number:2,duration:32}];
  assert.deepEqual(lapRows(laps,[{t:30,value:20},{t:62,value:41}]).map(l=>[l.strokes,l.swolf]),[[20,50],[21,53]]);
  assert.deepEqual(lapRows(laps,[]).map(l=>l.strokes),[null,null]);
  assert.deepEqual(lapRows(laps,[{t:30,value:20},{t:62,value:4}]).map(l=>l.strokes),[20,null]);
});
test('distance splits interpolate measurement times and include a final partial in the selected unit',()=>{
  const a=distanceSplits([{t:0,meters:0},{t:100,meters:1000},{t:250,meters:2500}],1000);
  assert.deepEqual(a.map(s=>[s.distanceMeters,s.duration]),[[1000,100],[1000,100],[500,50]]);assert.equal(a[2].partial,true);
  const mile=distanceSplits([{t:0,meters:0},{t:100,meters:2000}],1609.344);assert.equal(mile[0].distanceMeters,1609.344);
});
test('recording decoder reads the native 33-byte binary contract, ignores future kinds and keeps charts bounded',()=>{
  const buffer=new ArrayBuffer(33*2000),v=new DataView(buffer);
  for(let i=0;i<2000;i++){const p=i*33;v.setUint8(p,i===0?250:0);v.setFloat64(p+1,i,true);v.setFloat64(p+9,120+i%20,true);v.setFloat64(p+17,NaN,true);v.setFloat64(p+25,NaN,true);}
  const data=decodeRecording(buffer);assert.equal(data.counts.heartRate,1999);assert.ok(data.series.heartRate.length<=601);assert.equal(data.series.heartRate.at(-1).t,1999);
  assert.throws(()=>decodeRecording(new ArrayBuffer(7)),/incomplete/);
});
test('workout detail exposes all recorded metrics, route, pool laps, SWOLF, weather and raw recording access, with escaped content',()=>{
  const entries=mergeWorkouts([summary('s',{activity:'Pool swim',avgHeartRate:130,route:[{lat:40,lon:-74},{lat:40.1,lon:-74.1}],heartRateSeries:[{t:0,bpm:100},{t:60,bpm:130}],powerSeries:[{t:0,value:100},{t:60,value:120}],laps:[{number:1,duration:30},{number:2,duration:32}],strokeSeries:[{t:30,value:20},{t:62,value:41}],poolLengthMeters:25,insights:{averagePower:110},outdoorConditions:{temperatureF:70,humidity:.4,condition:'<script>alert(1)</script>'},samples:{$blob:'a'.repeat(64),size:2000},sampleCount:60})],null);
  const html=workoutHTML(entries[0]);
  assert.ok(html.includes('<h2 id="detail-title">Pool swim</h2>'));
  for(const text of ['Active time','Average heart rate','Recorded route','Heart rate','Power','Pool laps','SWOLF','Weather','Humidity','Load full recording'])assert.ok(html.includes(text),text);
  assert.ok(html.includes('&lt;script&gt;'));assert.ok(!html.includes('<script>'));
  assert.match(recordingHTML({counts:{accel:2},route:[],series:{accel:[{t:0,value:1},{t:1,value:2}]}},'miles'),/Acceleration magnitude/);
});

test('native split parity: stored distances are cumulative kilometres, never relabelled as miles',()=>{
  const entry=mergeWorkouts([summary('s',{distanceSplits:[{number:1,distanceMeters:1000,duration:400},{number:2,distanceMeters:2000,duration:410}]})],null)[0];
  const km=workoutHTML(entry,{unit:'kilometers'}),miles=workoutHTML(entry,{unit:'miles'});
  assert.ok(km.includes('Distance splits'));assert.equal((km.match(/<td>1 km<\/td>/g)??[]).length,2);
  assert.ok(!miles.includes('Distance splits'));
});
test('a shared workout cannot carry markup into the dialog: every split value is escaped',()=>{
  const entry=mergeWorkouts([summary('x',{totalDistance:1000,distanceSplits:[{number:'<b data-x>INJECT</b>',distanceMeters:1000,duration:300}]})],null)[0];
  const html=workoutHTML(entry,{unit:'kilometers'});
  assert.ok(!html.includes('<b data-x>INJECT</b>'));
  assert.ok(html.includes('&lt;b data-x&gt;INJECT&lt;/b&gt;'));
});
test('mergeWorkouts matches across 90-second bin edges and enforces strict 90,000 ms exclusion',()=>{
  const edge=Math.floor(start/90_000)*90_000;
  const nearForward=mergeWorkouts([summary('s1',{start:edge-1,end:edge+3_599_999})],{workouts:[health('h1',{start:swift(edge+89_998),end:swift(edge+3_689_998)})]});
  assert.equal(nearForward.length,1);
  assert.equal(nearForward[0].summary.id,'s1');
  assert.equal(nearForward[0].health.id,'h1');
  const nearBackward=mergeWorkouts([summary('s2',{start:edge+1,end:edge+3_600_001})],{workouts:[health('h2',{start:swift(edge-89_998),end:swift(edge+3_510_002)})]});
  assert.equal(nearBackward.length,1);
  assert.equal(nearBackward[0].summary.id,'s2');
  assert.equal(nearBackward[0].health.id,'h2');
  const exactBoundary=mergeWorkouts([summary('s3',{start:edge-45_000,end:edge+3_555_000})],{workouts:[health('h3',{start:swift(edge+45_000),end:swift(edge+3_645_000)})]});
  assert.equal(exactBoundary.length,2);
  assert.equal(exactBoundary.find(e=>e.summary?.id==='s3')?.health,null);
});
test('mergeWorkouts breaks equal-distance ties across bins by lowest bucket index',()=>{
  const edge=Math.floor(start/90_000)*90_000;
  const entries=mergeWorkouts([
    summary('s0',{start:edge+60_000,end:edge+3_660_000}),
    summary('s1',{start:edge-60_000,end:edge+3_540_000})
  ],{workouts:[health('h-tie',{start:swift(edge),end:swift(edge+3_600_000)})]});
  assert.equal(entries.length,2);
  assert.equal(entries.find(e=>e.summary.id==='s0')?.health?.id,'h-tie');
  assert.equal(entries.find(e=>e.summary.id==='s1')?.health,null);
});
test('mergeWorkouts re-indexes buckets when attached or preferred Health workouts shift start across bin edges',()=>{
  const edge=Math.floor(start/90_000)*90_000;
  const entries=mergeWorkouts([summary('s0',{start:edge-1_000,end:edge+3_599_000})],{workouts:[
    health('h-whoop',{source:'WHOOP',start:swift(edge+80_000),end:swift(edge+3_680_000)}),
    health('h-watch',{source:'Apple Watch',start:swift(edge+160_000),end:swift(edge+3_760_000)}),
    health('h-strava',{source:'Strava',start:swift(edge+240_000),end:swift(edge+3_840_000)})
  ]});
  assert.equal(entries.length,1);
  assert.equal(entries[0].summary.id,'s0');
  assert.equal(entries[0].health.id,'h-watch');
});
test('mergeWorkouts handles non-finite timestamps without matching or throwing',()=>{
  const entries=mergeWorkouts([
    summary('s-nan',{start:NaN,end:NaN}),
    summary('s-undef',{start:undefined,end:undefined}),
    summary('s-inf',{start:Infinity,end:Infinity}),
    summary('s-ok',{start,end:start+3_600_000})
  ],{workouts:[
    health('h-nan',{start:NaN,end:NaN}),
    health('h-ninf',{start:-Infinity,end:-Infinity}),
    health('h-ok',{start:swift(start+1_000),end:swift(start+3_601_000)})
  ]});
  assert.equal(entries.length,6);
  const ok=entries.find(e=>e.summary?.id==='s-ok');
  assert.equal(ok?.health?.id,'h-ok');
  assert.equal(entries.find(e=>e.summary?.id==='s-nan')?.health,null);
  assert.equal(entries.find(e=>e.summary?.id==='s-undef')?.health,null);
  assert.equal(entries.find(e=>e.summary?.id==='s-inf')?.health,null);
});
test('mergeWorkouts matches linear-scan reference across randomized inputs',()=>{
  const rank=(w,own)=>{
    if(own&&w.sourceBundleID===own)return 100;
    const s=String(w.source??'').toLowerCase();
    if(s==='banana')return 95;if(s.includes('apple watch')||s.includes('apple\u00a0watch'))return 90;
    if(s.includes('workoutdoors'))return 80;if(['nike','slopes','daypart'].some(x=>s.includes(x)))return 70;
    if(s.includes('strava'))return 40;if(s.includes('whoop'))return 20;return 50;
  };
  const score=w=>((w.distanceMeters??0)>0?4:0)+(w.avgHeartRate!=null?2:0)+((w.energyKcal??0)>0?1:0);
  const better=(a,b,own)=>{const ar=rank(a,own),br=rank(b,own);if(ar!==br)return ar>br;const ac=score(a),bc=score(b);return ac!==bc?ac>bc:String(a.id)<String(b.id);};
  const linearMerge=(records,payload,ownBundleID)=>{
    const summaries=records.map(r=>({...r.fields,id:r.id})),hidden=new Set(payload?.hiddenWorkoutIDs??[]);
    const hList=(payload?.workouts??[]).filter(w=>!hidden.has(w.id)).map(w=>({...w,start:swiftMillis(w.start),end:swiftMillis(w.end)}));
    const buckets=[];
    const bucketStart=e=>e.health?.start??e.summary?.start;
    const near=t=>buckets.map((e,i)=>({i,d:Math.abs(bucketStart(e)-t)})).filter(e=>e.d<90_000).sort((a,b)=>a.d-b.d)[0]?.i;
    for(const s of summaries)if(near(s.start)==null)buckets.push({summary:s,health:null});
    for(const w of hList){const i=near(w.start);if(i==null)buckets.push({health:w,summary:null});else if(!buckets[i].health||better(w,buckets[i].health,ownBundleID))buckets[i].health=w;}
    return buckets.map(({health:h,summary:s})=>({id:s?.id??h.id,type:'workout.entry',summary:s,health:h,fields:{...s,
      activity:h?.activity??s?.activity??'Workout',start:h?.start??s?.start,end:h?.end??s?.end,
      durationSeconds:h?.duration??activeSeconds(s),totalDistance:h?.distanceMeters??s?.totalDistance,
      totalEnergy:h?.energyKcal??s?.totalEnergy,avgHeartRate:h?.avgHeartRate??s?.avgHeartRate,maxHeartRate:h?.maxHeartRate,
      source:h?.source??'Banana',poolLengthMeters:s?.poolLengthMeters??h?.lapLengthMeters}})).sort((a,b)=>b.fields.start-a.fields.start);
  };
  let seed=0x5eed1234;
  const rand=()=>{seed=(seed+0x6d2b79f5)|0;let t=Math.imul(seed^(seed>>>15),1|seed);t=(t+Math.imul(t^(t>>>7),61|t))^t;return((t^(t>>>14))>>>0)/4294967296;};
  const sources=['Banana','Apple Watch','WorkOutDoors','Nike Run Club','Strava','WHOOP','Garmin'];
  const offsets=[-90_001,-90_000,-89_999,-60_000,-45_000,-1,0,1,45_000,60_000,89_999,90_000,90_001];
  const base=Math.floor(start/90_000)*90_000;
  for(let trial=0;trial<40;trial++){
    const centers=Array.from({length:12},(_,i)=>base+i*180_000+Math.floor(rand()*90_000));
    const records=[],workouts=[],hiddenWorkoutIDs=[];
    const nSummaries=5+Math.floor(rand()*25),nHealth=10+Math.floor(rand()*50);
    for(let i=0;i<nSummaries;i++){
      const c=centers[Math.floor(rand()*centers.length)];
      const t=rand()<0.05?NaN:c+offsets[Math.floor(rand()*offsets.length)];
      records.push(summary(`s-${trial}-${i}`,{start:t,end:Number.isFinite(t)?t+1_800_000:t}));
    }
    for(let i=0;i<nHealth;i++){
      const c=centers[Math.floor(rand()*centers.length)];
      const t=rand()<0.05?NaN:c+offsets[Math.floor(rand()*offsets.length)];
      const id=`h-${trial}-${i}`;
      if(rand()<0.08)hiddenWorkoutIDs.push(id);
      workouts.push(health(id,{
        start:Number.isFinite(t)?swift(t):t,
        end:Number.isFinite(t)?swift(t+1_800_000):t,
        source:sources[Math.floor(rand()*sources.length)],
        sourceBundleID:rand()<0.15?'app.banana.own':undefined,
        distanceMeters:rand()<0.5?5000:0,
        avgHeartRate:rand()<0.5?145:null,
        energyKcal:rand()<0.5?350:0
      }));
    }
    const payload={hiddenWorkoutIDs,workouts};
    const ownBundleID=trial%2===0?'app.banana.own':undefined;
    assert.deepEqual(mergeWorkouts(records,payload,ownBundleID),linearMerge(records,payload,ownBundleID));
  }
});

test('mergeWorkouts bounds the neighbor scan even for extreme finite timestamps',()=>{
  for(const time of [Number.MAX_VALUE,-Number.MAX_VALUE]){
    const entries=mergeWorkouts([summary('one',{start:time}),summary('two',{start:time})],{});
    assert.deepEqual(entries.map(entry=>entry.id),['one']);
  }
});

test('pool lap table renders a visible Fastest pill badge on the fastest lap and on every tied fastest lap',()=>{
  const single=mergeWorkouts([summary('swim-1',{activity:'Pool swim',laps:[{number:1,duration:32},{number:2,duration:29},{number:3,duration:31}],strokeSeries:[{t:32,value:20},{t:61,value:39},{t:92,value:60}]})],null)[0];
  const singleHTML=workoutHTML(single);
  assert.equal((singleHTML.match(/<span class="pill">Fastest<\/span>/g)??[]).length,1);
  assert.match(singleHTML,/<tr class="fastest-lap"><td>2 <span class="pill">Fastest<\/span><\/td>/);
  assert.match(singleHTML,/<tr ><td>1<\/td>/);
  assert.match(singleHTML,/<tr ><td>3<\/td>/);

  const tied=mergeWorkouts([summary('swim-2',{activity:'Pool swim',laps:[{number:1,duration:30},{number:2,duration:33},{number:3,duration:30}],strokeSeries:[{t:30,value:18},{t:63,value:38},{t:93,value:56}]})],null)[0];
  const tiedHTML=workoutHTML(tied);
  assert.equal((tiedHTML.match(/<span class="pill">Fastest<\/span>/g)??[]).length,2);
  assert.match(tiedHTML,/<tr class="fastest-lap"><td>1 <span class="pill">Fastest<\/span><\/td>/);
  assert.match(tiedHTML,/<tr ><td>2<\/td>/);
  assert.match(tiedHTML,/<tr class="fastest-lap"><td>3 <span class="pill">Fastest<\/span><\/td>/);
});

let appTestNonce=0;
function deferred(){
  let resolve,reject;
  const promise=new Promise((res,rej)=>{resolve=res;reject=rej;});
  return {promise,resolve,reject};
}
function jsonResponse(body,status=200){
  return {
    ok:status>=200&&status<300,
    status,
    async json(){return body;},
    async arrayBuffer(){return new TextEncoder().encode(JSON.stringify(body)).buffer;},
  };
}
function blobResponse(payload,status=200){
  const bytes=new TextEncoder().encode(JSON.stringify(payload));
  return {
    ok:status>=200&&status<300,
    status,
    async json(){return payload;},
    async arrayBuffer(){return bytes.buffer.slice(0);},
  };
}
async function flushTurns(count=8){
  for(let i=0;i<count;i++)await new Promise(resolve=>setImmediate(resolve));
}
async function withAppHarness({hash,storageEntries=[],fetchHandler},run){
  const docListeners=new Map(),winListeners=new Map();
  const makeEl=(id='')=>{
    const elListeners=new Map();
    return {
      id,
      content:'/app/',
      hidden:false,
      inert:false,
      disabled:false,
      open:false,
      value:'',
      placeholder:'',
      href:'',
      textContent:'',
      innerHTML:'',
      dataset:{},
      classList:{toggle(){},add(){},contains(){return false;}},
      style:{setProperty(){}},
      attrs:new Map(),
      setAttribute(k,v){this.attrs.set(k,String(v));},
      getAttribute(k){return this.attrs.get(k)??null;},
      removeAttribute(k){this.attrs.delete(k);},
      hasAttribute(k){return this.attrs.has(k);},
      replaceChildren(){this.innerHTML='';},
      contains(){return false;},
      querySelector(){return null;},
      querySelectorAll(){return [];},
      close(){this.open=false;},
      showModal(){this.open=true;},
      focus(){},
      addEventListener(type,fn){
        if(!elListeners.has(type))elListeners.set(type,[]);
        elListeners.get(type).push(fn);
      },
      click(){
        for(const fn of elListeners.get('click')??[])fn({target:this});
      },
    };
  };
  const elements=new Map();
  const getEl=selector=>{
    if(!elements.has(selector))elements.set(selector,makeEl(selector));
    return elements.get(selector);
  };
  const storage=new Map(storageEntries);
  const doc={
    hidden:false,
    title:'',
    activeElement:null,
    querySelector:getEl,
    querySelectorAll:()=>[],
    addEventListener(type,fn){
      if(!docListeners.has(type))docListeners.set(type,[]);
      docListeners.get(type).push(fn);
    },
    createElement:tag=>makeEl(tag),
  };
  const win={
    addEventListener(type,fn){
      if(!winListeners.has(type))winListeners.set(type,[]);
      winListeners.get(type).push(fn);
    },
    dispatch(type){
      for(const fn of winListeners.get(type)??[])fn();
    },
  };
  const loc={
    pathname:'/app/',
    origin:'https://banana.example',
    hash,
    get href(){return `https://banana.example/app/${this.hash}`;},
    assign(){},
    reload(){},
  };
  const ls={
    get length(){return storage.size;},
    key:i=>[...storage.keys()][i]??null,
    getItem:k=>storage.has(k)?storage.get(k):null,
    setItem:(k,v)=>{storage.set(k,String(v));},
    removeItem:k=>{storage.delete(k);},
  };
  const saved={
    document:globalThis.document,
    window:globalThis.window,
    location:globalThis.location,
    localStorage:globalThis.localStorage,
    requestAnimationFrame:globalThis.requestAnimationFrame,
    fetch:globalThis.fetch,
    setInterval:globalThis.setInterval,
    HTMLImageElement:globalThis.HTMLImageElement,
  };
  const unhandled=[];
  const onUnhandled=reason=>{unhandled.push(reason);};
  process.on('unhandledRejection',onUnhandled);
  Object.assign(globalThis,{
    document:doc,
    window:win,
    location:loc,
    localStorage:ls,
    requestAnimationFrame:()=>0,
    fetch:fetchHandler,
    setInterval:()=>0,
    HTMLImageElement:class HTMLImageElement {},
  });
  try{
    await import(`../public/app/assets/app.js?case=${++appTestNonce}`);
    await run({getEl,loc,win,unhandled});
    await flushTurns();
    assert.deepEqual(unhandled,[]);
  }finally{
    process.off('unhandledRejection',onUnhandled);
    Object.assign(globalThis,saved);
  }
}

const sampleAccount=(overrides={})=>({
  email:'noor@plan.example',
  name:'Noor Haddad',
  shared:false,
  consents:{health:true},
  counts:{},
  preferences:{distanceUnit:'kilometers'},
  contentVersion:'v1',
  ...overrides,
});

test('workouts view starts health.workout and health.snapshot concurrently before either resolves',async()=>{
  const now=Date.now(),yesterday=now-86_400_000;
  const workoutGate=deferred(),snapshotGate=deferred(),blobGate=deferred();
  const requested=[];
  await withAppHarness({
    hash:'#workouts',
    fetchHandler:async url=>{
      const u=new URL(url,'https://banana.example');
      requested.push(u.pathname+u.search);
      if(u.pathname==='/app/api/account')return jsonResponse(sampleAccount());
      if(u.pathname==='/app/api/records'&&u.searchParams.get('type')==='health.workout'){
        await workoutGate.promise;
        return jsonResponse({records:[{id:'w1',fields:{activity:'Outdoor run',start:yesterday,end:yesterday+1_800_000,totalDistance:5000}}],next:null});
      }
      if(u.pathname==='/app/api/records'&&u.searchParams.get('type')==='health.snapshot'){
        await snapshotGate.promise;
        return jsonResponse({records:[{id:'snap1',fields:{v:{$blob:'snap-hash'}}}],next:null});
      }
      if(u.pathname==='/app/api/blob'){
        await blobGate.promise;
        return blobResponse({trends:{},workouts:[{id:'h1',activity:'Outdoor run',start:swift(yesterday),end:swift(yesterday+1_800_000),duration:1800,distanceMeters:5200,source:'Apple Watch'}]});
      }
      throw new Error(`Unexpected fetch: ${url}`);
    },
  },async({getEl})=>{
    await flushTurns();
    assert.ok(requested.some(r=>r.includes('type=health.workout')));
    assert.ok(requested.some(r=>r.includes('type=health.snapshot')));
    workoutGate.resolve();
    snapshotGate.resolve();
    blobGate.resolve();
    await flushTurns();
    const html=getEl('#content').innerHTML;
    assert.match(html,/Outdoor run/);
    assert.match(html,/Apple Watch/);
  });
});

test('health view prefetches health.workout alongside health.snapshot, deduplicates snapshot, and preserves section order',async()=>{
  const now=Date.now(),yesterday=now-86_400_000;
  const workoutGate=deferred(),snapshotGate=deferred(),blobGate=deferred();
  const requested=[];
  await withAppHarness({
    hash:'#health',
    fetchHandler:async url=>{
      const u=new URL(url,'https://banana.example');
      requested.push(u.pathname+u.search);
      if(u.pathname==='/app/api/account')return jsonResponse(sampleAccount());
      if(u.pathname==='/app/api/records'&&u.searchParams.get('type')==='health.snapshot'){
        await snapshotGate.promise;
        return jsonResponse({records:[{id:'snap1',fields:{v:{$blob:'snap-hash'}}}],next:null});
      }
      if(u.pathname==='/app/api/records'&&u.searchParams.get('type')==='health.workout'){
        await workoutGate.promise;
        return jsonResponse({records:[{id:'w1',fields:{activity:'Tempo run',start:yesterday,end:yesterday+1_800_000,totalDistance:6000}}],next:null});
      }
      if(u.pathname==='/app/api/blob'){
        await blobGate.promise;
        return blobResponse({
          trends:{steps:[{date:swift(yesterday),value:9000}],nights:[]},
          workouts:[{id:'h1',activity:'Tempo run',start:swift(yesterday),end:swift(yesterday+1_800_000),duration:1800,distanceMeters:6000,source:'Apple Watch'}],
        });
      }
      throw new Error(`Unexpected fetch: ${url}`);
    },
  },async({getEl})=>{
    await flushTurns();
    assert.equal(requested.filter(r=>r.includes('type=health.snapshot')).length,1);
    assert.equal(requested.filter(r=>r.includes('type=health.workout')).length,1);
    snapshotGate.resolve();
    blobGate.resolve();
    workoutGate.resolve();
    await flushTurns();
    const html=getEl('#content').innerHTML;
    assert.match(html,/Steps/);
    assert.match(html,/Tempo run/);
    assert.ok(html.indexOf('measure-grid')<html.indexOf('<h2>Workouts</h2>'));
  });
});

test('workouts view falls back to available recordings when snapshot fails',async()=>{
  const now=Date.now(),yesterday=now-86_400_000;
  await withAppHarness({
    hash:'#workouts',
    fetchHandler:async url=>{
      const u=new URL(url,'https://banana.example');
      if(u.pathname==='/app/api/account')return jsonResponse(sampleAccount());
      if(u.pathname==='/app/api/records'&&u.searchParams.get('type')==='health.workout'){
        return jsonResponse({records:[{id:'w1',fields:{activity:'Trail run',start:yesterday,end:yesterday+1_800_000,totalDistance:4000}}],next:null});
      }
      if(u.pathname==='/app/api/records'&&u.searchParams.get('type')==='health.snapshot'){
        return jsonResponse({error:'Snapshot unavailable right now.'},503);
      }
      throw new Error(`Unexpected fetch: ${url}`);
    },
  },async({getEl})=>{
    await flushTurns();
    const html=getEl('#content').innerHTML;
    assert.match(html,/Apple Health history could not be loaded\. Showing available recordings\. Snapshot unavailable right now\./);
    assert.match(html,/Trail run/);
  });
});

test('records(health.workout) failure propagates to error view without unhandled snapshot rejection',async()=>{
  await withAppHarness({
    hash:'#workouts',
    fetchHandler:async url=>{
      const u=new URL(url,'https://banana.example');
      if(u.pathname==='/app/api/account')return jsonResponse(sampleAccount());
      if(u.pathname==='/app/api/records'&&u.searchParams.get('type')==='health.workout'){
        return jsonResponse({error:'Workout history failed.'},500);
      }
      if(u.pathname==='/app/api/records'&&u.searchParams.get('type')==='health.snapshot'){
        return jsonResponse({error:'Snapshot failed too.'},500);
      }
      throw new Error(`Unexpected fetch: ${url}`);
    },
  },async({getEl})=>{
    await flushTurns();
    const html=getEl('#content').innerHTML;
    assert.match(html,/Could not load this view/);
    assert.match(html,/Workout history failed\./);
  });
});

test('health view propagates snapshot or workout errors without unhandled rejections',async()=>{
  const now=Date.now(),yesterday=now-86_400_000;
  await withAppHarness({
    hash:'#health',
    fetchHandler:async url=>{
      const u=new URL(url,'https://banana.example');
      if(u.pathname==='/app/api/account')return jsonResponse(sampleAccount());
      if(u.pathname==='/app/api/records'&&u.searchParams.get('type')==='health.snapshot'){
        return jsonResponse({records:[{id:'snap1',fields:{v:{$blob:'snap-hash'}}}],next:null});
      }
      if(u.pathname==='/app/api/blob'){
        return blobResponse({trends:{steps:[{date:swift(yesterday),value:8000}],nights:[]},workouts:[]});
      }
      if(u.pathname==='/app/api/records'&&u.searchParams.get('type')==='health.workout'){
        return jsonResponse({error:'Workout feed failed.'},500);
      }
      throw new Error(`Unexpected fetch: ${url}`);
    },
  },async({getEl})=>{
    await flushTurns();
    const html=getEl('#content').innerHTML;
    assert.match(html,/Could not load this view/);
    assert.match(html,/Workout feed failed\./);
  });

  const workoutGate=deferred();
  await withAppHarness({
    hash:'#health',
    fetchHandler:async url=>{
      const u=new URL(url,'https://banana.example');
      if(u.pathname==='/app/api/account')return jsonResponse(sampleAccount());
      if(u.pathname==='/app/api/records'&&u.searchParams.get('type')==='health.snapshot'){
        return jsonResponse({error:'Snapshot fetch failed.'},500);
      }
      if(u.pathname==='/app/api/records'&&u.searchParams.get('type')==='health.workout'){
        await workoutGate.promise;
        return jsonResponse({error:'Background workout failed.'},500);
      }
      throw new Error(`Unexpected fetch: ${url}`);
    },
  },async({getEl})=>{
    await flushTurns();
    const html=getEl('#content').innerHTML;
    assert.match(html,/Could not load this view/);
    assert.match(html,/Snapshot fetch failed\./);
    workoutGate.resolve();
    await flushTurns();
  });
});

test('health view skips health.workout fetch when workoutLog metric is hidden',async()=>{
  const now=Date.now(),yesterday=now-86_400_000;
  const requested=[];
  const prefKey=JSON.stringify(['banana.health.metrics','noor@plan.example','own']);
  await withAppHarness({
    hash:'#health',
    storageEntries:[[prefKey,JSON.stringify(['heightMeters','workoutLog'])]],
    fetchHandler:async url=>{
      const u=new URL(url,'https://banana.example');
      requested.push(u.pathname+u.search);
      if(u.pathname==='/app/api/account')return jsonResponse(sampleAccount());
      if(u.pathname==='/app/api/records'&&u.searchParams.get('type')==='health.snapshot'){
        return jsonResponse({records:[{id:'snap1',fields:{v:{$blob:'snap-hash'}}}],next:null});
      }
      if(u.pathname==='/app/api/blob'){
        return blobResponse({trends:{steps:[{date:swift(yesterday),value:7500}],nights:[]},workouts:[]});
      }
      throw new Error(`Unexpected fetch: ${url}`);
    },
  },async({getEl})=>{
    await flushTurns();
    assert.equal(requested.filter(r=>r.includes('type=health.workout')).length,0);
    assert.match(getEl('#content').innerHTML,/Steps/);
    assert.doesNotMatch(getEl('#content').innerHTML,/<h2>Workouts<\/h2>/);
  });
});

test('health view returns waiting state on empty snapshot without unhandled workout rejection',async()=>{
  const workoutGate=deferred();
  await withAppHarness({
    hash:'#health',
    fetchHandler:async url=>{
      const u=new URL(url,'https://banana.example');
      if(u.pathname==='/app/api/account')return jsonResponse(sampleAccount());
      if(u.pathname==='/app/api/records'&&u.searchParams.get('type')==='health.snapshot'){
        return jsonResponse({records:[],next:null});
      }
      if(u.pathname==='/app/api/records'&&u.searchParams.get('type')==='health.workout'){
        await workoutGate.promise;
        return jsonResponse({error:'Background workout fetch failed.'},500);
      }
      throw new Error(`Unexpected fetch: ${url}`);
    },
  },async({getEl})=>{
    await flushTurns();
    assert.match(getEl('#content').innerHTML,/Waiting for your iPhone/);
    workoutGate.resolve();
    await flushTurns();
  });
});

test('obsolete snapshot settling after refresh does not clear the newer in-flight snapshotPromise',async()=>{
  const snapGates=[deferred(),deferred()];
  const workoutGates=[deferred(),deferred()];
  let snapCount=0,workoutCount=0;
  await withAppHarness({
    hash:'#health',
    fetchHandler:async url=>{
      const u=new URL(url,'https://banana.example');
      if(u.pathname==='/app/api/account')return jsonResponse(sampleAccount());
      if(u.pathname==='/app/api/records'&&u.searchParams.get('type')==='health.snapshot'){
        const gate=snapGates[snapCount++];
        if(gate)await gate.promise;
        return jsonResponse({records:[],next:null});
      }
      if(u.pathname==='/app/api/records'&&u.searchParams.get('type')==='health.workout'){
        const gate=workoutGates[workoutCount++];
        if(gate)await gate.promise;
        return jsonResponse({records:[],next:null});
      }
      throw new Error(`Unexpected fetch: ${url}`);
    },
  },async({getEl,loc,win})=>{
    await flushTurns();
    assert.equal(snapCount,1);
    getEl('#refresh').click();
    await flushTurns();
    assert.equal(snapCount,2);
    snapGates[0].resolve();
    workoutGates[0].resolve();
    await flushTurns();
    loc.hash='#workouts';
    win.dispatch('hashchange');
    await flushTurns();
    assert.equal(snapCount,2);
    snapGates[1].resolve();
    workoutGates[1].resolve();
    await flushTurns();
  });
});

