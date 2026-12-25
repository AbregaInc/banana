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
