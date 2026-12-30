import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { setup, device, DAY, START } from './helpers.js';
import { sha256Hex } from '../src/crypto.js';
import { readBusy } from '../src/booking/busy.js';
import { calendarInfoID } from '../src/calendar-preferences.js';
import { createVault } from '../src/crypto.js';
import { createSigner } from '../src/booking/sign.js';
import { GoogleRefused } from '../src/google.js';
import { lzfseDecompress } from '../public/app/assets/vendor/lzfse.js';
import { decodePacked } from '../public/app/assets/packed-decode.js';
import { page } from '../src/web/page.js';

async function fixture() {
  const s=setup();
  s.google.person('ann','ann-sub','ann@example.com',null,{name:'Ann'});
  const who=(await s.signIn('ann',device('phone-ann-0001'))).json;
  const space=`sp_${who.account.id}`;
  async function login() {
    const start=await s.app.request('/app/auth/google');
    const redirect=new URL(start.headers.get('location'));
    const nonce=start.headers.get('set-cookie').split(';')[0];
    const end=await s.app.request(`/v1/google/callback?${new URLSearchParams({state:redirect.searchParams.get('state'),code:'ann'})}`,{headers:{cookie:nonce}});
    const cookies=end.headers.getSetCookie();
    const cookie=cookies.find(c=>c.startsWith('__Host-banana-web=')).split(';')[0];
    return {start,redirect,end,cookie};
  }
  const auth=await login();
  const get=(path,cookie=auth.cookie)=>s.app.request(path,{headers:{cookie}});
  const put=async(type,id,fields)=>{
    const clocks=Object.fromEntries(Object.keys(fields).map(k=>[k,`${s.now()}.0000.phone`]));
    return s.call('POST','/v2/sync',{session:who.session,body:{device:'phone-ann-0001',changes:[{type,id,set:fields,clocks}]}});
  };
  return {s,who,space,auth,get,put,login};
}

test('web: shell is public, personal reads need a distinct web session; nothing is cached',async()=>{
  const {s,who,get}=await fixture();
  const shell=await s.app.request('/app/');
  assert.equal(shell.status,200);
  const shellHTML=await shell.text();
  assert.match(shellHTML,/Continue with Google/);
  assert.match(shellHTML,/<p class="login-error" id="login-error" role="alert"><\/p>/);
  assert.match(shellHTML,/<p id="notice" class="notice" role="status"><\/p>/);
  assert.match(shellHTML,/<div id="live-filters" role="group" aria-label="Filters"><\/div><div id="filter-issues" role="status" aria-atomic="true"><\/div>/);
  assert.match(shellHTML,/<p id="content-status" class="loading" role="status">Loading…<\/p><div id="content" aria-busy="true"><\/div>/);
  assert.match(shellHTML,/<dialog id="detail" aria-labelledby="detail-title">/);
  assert.equal(shell.headers.get('cache-control'),'no-store');
  assert.match(shell.headers.get('content-security-policy'),/frame-ancestors 'none'/);
  assert.equal((await s.app.request('/app/api/account')).status,401);
  assert.equal((await s.call('GET','/app/api/account',{session:who.session})).status,401);
  const r=await get('/app/api/account');assert.equal(r.status,200);assert.equal((await r.json()).email,'ann@example.com');
  assert.equal(r.headers.get('cache-control'),'no-store');
});

test('web: Google state is browser-bound, short-lived, signed, and separate from booking',async()=>{
  const {s,auth}=await fixture();
  assert.equal(auth.redirect.searchParams.get('redirect_uri'),'https://service.test/v1/google/callback');
  assert.equal(auth.redirect.searchParams.get('scope'),'openid email profile');
  assert.match(auth.start.headers.get('set-cookie'),/HttpOnly/);assert.match(auth.start.headers.get('set-cookie'),/Secure/);
  const state=auth.redirect.searchParams.get('state');
  for(const cookie of ['', '__Host-banana-web-login=wrong']) {
    const r=await s.app.request(`/v1/google/callback?${new URLSearchParams({state,code:'ann'})}`,{headers:{cookie}});
    assert.match(r.headers.get('location'),/error=expired/);
  }
  const start=await s.app.request('/app/auth/google');
  const cookie=start.headers.get('set-cookie').split(';')[0],nonce=cookie.split('=')[1];
  const signed=await createSigner(s.deps.config.tokenKey).seal('connect',{n:nonce},s.now()+600_000);
  const wrong=await s.app.request(`/v1/google/callback?${new URLSearchParams({state:signed,code:'ann'})}`,{headers:{cookie}});
  assert.match(wrong.headers.get('location'),/error=expired/);
  s.advance(601_000);
  const expired=await s.app.request(`/v1/google/callback?${new URLSearchParams({state:new URL(start.headers.get('location')).searchParams.get('state'),code:'ann'})}`,{headers:{cookie}});
  assert.match(expired.headers.get('location'),/error=expired/);
});

test('web: sign-in sets a host-only cookie, stores a hash, creates no device, grants no native API access',async()=>{
  const {s,auth,who}=await fixture();
  assert.equal(auth.end.status,303);assert.equal(auth.end.headers.get('location'),'https://service.test/app/');
  const raw=auth.cookie.split('=')[1];
  const row=await s.db.first("SELECT * FROM sessions WHERE token_hash = ?",await sha256Hex(raw));
  assert.equal(row.kind,'web');assert.equal(row.account_id,who.account.id);
  assert.equal(await s.count('devices'),1);
  assert.equal((await s.call('GET','/v1/account',{session:raw})).status,401);
  assert.equal((await s.call('DELETE','/v1/account',{session:raw})).status,401);
  const header=auth.end.headers.getSetCookie().find(c=>c.startsWith('__Host-banana-web='));
  assert.match(header,/HttpOnly/);assert.match(header,/SameSite=Lax/);assert.match(header,/Secure/);assert.doesNotMatch(header,/Domain=/);
});

test('web: an unknown Google identity cannot create or view an account',async()=>{
  const {s}=await fixture();s.google.person('other','other-sub','other@example.com');
  const start=await s.app.request('/app/auth/google');
  const r=await s.app.request(`/v1/google/callback?${new URLSearchParams({state:new URL(start.headers.get('location')).searchParams.get('state'),code:'other'})}`,{headers:{cookie:start.headers.get('set-cookie').split(';')[0]}});
  assert.match(r.headers.get('location'),/error=no_account/);assert.equal(await s.count('accounts'),1);
});

test('web: private reads are account-scoped even if another space is requested',async()=>{
  const {s,get,put}=await fixture();await put('plan.routine','routine-a',{name:'Ann routine'});
  s.google.person('bob','bob-sub','bob@example.com');const bob=(await s.signIn('bob',device('phone-bob-0001'))).json;
  await s.deps.spaces.get(`sp_${bob.account.id}`).sync({platform:'iphone',device:'bob',now:s.now(),changes:[{type:'plan.routine',id:'routine-b',set:{name:'Bob private routine'},clocks:{name:`${s.now()}.0000.bob`}}]});
  const r=await(await get(`/app/api/records?type=plan.routine&space=sp_${bob.account.id}`)).json();
  assert.deepEqual(r.records.map(r=>r.fields.name),['Ann routine']);
});

test('web: pagination crosses tombstones without losing later records and rejects uncatalogued reads',async()=>{
  const {s,space,get}=await fixture();
  const changes=Array.from({length:205},(_,i)=>({type:'plan.routine',id:`r-${String(i).padStart(3,'0')}`,set:{name:`Routine ${i}`},clocks:{name:`${s.now()}.0000.phone`},...(i<100?{delete:`${s.now()}.0001.phone`}:{})}));
  await s.deps.spaces.get(space).sync({platform:'iphone',device:'phone',now:s.now(),changes});
  const a=await(await get('/app/api/records?type=plan.routine')).json();assert.equal(a.records.length,0);assert.equal(a.next,'r-099');
  const b=await(await get(`/app/api/records?type=plan.routine&after=${a.next}`)).json();assert.equal(b.records.length,100);
  const c=await(await get(`/app/api/records?type=plan.routine&after=${b.next}`)).json();assert.equal(c.records.length,5);assert.equal(c.next,null);
  assert.equal((await get('/app/api/records?type=google_links')).status,400);
  assert.equal((await get('/app/api/records?type=core.appSettings')).status,400);
});

test('web: Health and food records, counts and files follow the same consent gate',async()=>{
  const {s,space,get,put}=await fixture();
  const stub=s.deps.spaces.get(space);await stub.setConsent('health',{version:'1',at:START});
  const bytes=new TextEncoder().encode('photo'),sha=await sha256Hex('photo');
  await s.deps.blobs.put(`s/${space}/${sha}`,new Blob([bytes]).stream(),{sha256:sha});
  await stub.recordBlob(sha,bytes.length,s.now(),'food.mealPhoto');
  await put('food.meal','meal',{name:'Lunch'});await put('food.mealPhoto','photo',{v:{$blob:sha,ext:'jpg',size:bytes.length}});
  assert.equal((await(await get('/app/api/account')).json()).counts['food.meal'],1);
  assert.equal((await(await get('/app/api/records?type=food.meal')).json()).records.length,1);
  const photo='/app/api/blob?type=food.mealPhoto&id=photo&field=v';
  const found=await get(photo);assert.equal(found.status,200);assert.equal(found.headers.get('content-type'),'image/jpeg');assert.equal(found.headers.get('cache-control'),'no-store');
  await stub.withdrawConsent('health');
  assert.equal((await(await get('/app/api/records?type=food.meal')).json()).records.length,0);
  assert.equal((await get(photo)).status,404);
  assert.equal((await(await get('/app/api/account')).json()).counts['food.meal'],undefined);
});

test('web: files must be referenced by a live record, arbitrary hashes and deleted records do not expose blobs',async()=>{
  const {s,space,get,put}=await fixture();
  const sha=await sha256Hex('audio');await s.deps.blobs.put(`s/${space}/${sha}`,new Blob(['audio']).stream(),{sha256:sha});
  await s.deps.spaces.get(space).recordBlob(sha,5,s.now(),'notes.voiceNote');
  await put('notes.voiceNote','note',{transcript:'A thought',audio:{$blob:sha,ext:'m4a',size:5}});
  const path='/app/api/blob?type=notes.voiceNote&id=note&field=audio';
  const found=await get(path);assert.equal(found.status,200);assert.equal(await found.text(),'audio');
  assert.equal((await get('/app/api/blob?type=notes.voiceNote&id=other&field=audio')).status,404);
  assert.equal((await get(`/app/api/blob?sha=${sha}`)).status,400);
  await s.deps.spaces.get(space).sync({platform:'iphone',device:'phone',now:s.now(),changes:[{type:'notes.voiceNote',id:'note',delete:`${s.now()}.0001.phone`}]});
  assert.equal((await get(path)).status,404);
});

test('web: logout checks origin, revokes only this browser, and sessions expire after thirty days',async()=>{
  const {s,auth,get,who}=await fixture();
  assert.equal((await s.app.request('/app/auth/logout',{method:'POST',headers:{cookie:auth.cookie,origin:'https://attacker.test'}})).status,403);
  assert.equal((await get('/app/api/account')).status,200);
  const other=await fixture();other.s.advance(31*DAY);assert.equal((await other.get('/app/api/account')).status,401);
  const out=await s.app.request('/app/auth/logout',{method:'POST',headers:{cookie:auth.cookie,origin:'https://service.test'}});
  assert.equal(out.status,204);assert.equal((await get('/app/api/account')).status,401);
  assert.equal(out.headers.get('clear-site-data'),'"cache", "storage"','saved views and filters leave the browser too');
  assert.doesNotMatch(out.headers.get('clear-site-data'),/cookies/,'other cookies on the host are left alone');
  assert.equal((await s.call('GET','/v1/account',{session:who.session})).status,200);
});

test('web: record writes are not exposed and signed-out HTML contains no personal data',async()=>{
  const {s,auth}=await fixture();
  for(const method of ['POST','PUT','DELETE'])assert.equal((await s.app.request('/app/api/records',{method,headers:{cookie:auth.cookie},body:'{}'})).status,404);
  const html=await(await s.app.request('/app/')).text();assert.doesNotMatch(html,/ann@example.com/);assert.doesNotMatch(html,/localStorage/);
});

test('web: browser LZFSE decoder reads actual Apple-compressed snapshots and transcripts',()=>{
  const packed=readFileSync(new URL('./fixtures/web-health.lzfse',import.meta.url));
  assert.equal(packed.subarray(0,6).toString(),'LZFSE1');
  const health=JSON.parse(new TextDecoder().decode(lzfseDecompress(packed.subarray(6))));
  assert.equal(health.trends.restingHR.length,30);assert.equal(health.trends.restingHR[0].value,55);
  const transcript=JSON.parse(new TextDecoder().decode(lzfseDecompress(readFileSync(new URL('./fixtures/web-transcript.lzfse',import.meta.url)))));
  assert.equal(transcript.words.length,3000);assert.equal(transcript.words[2999].text,'word2999');
  assert.throws(()=>lzfseDecompress(new Uint8Array([1,2,3,4])));
});

test('web: decodePacked decodes marked LZFSE, raw LZFSE, plain JSON, and rejects corrupt input',()=>{
  const healthBytes=readFileSync(new URL('./fixtures/web-health.lzfse',import.meta.url));
  const healthBuffer=healthBytes.buffer.slice(healthBytes.byteOffset,healthBytes.byteOffset+healthBytes.byteLength);
  const health=decodePacked(healthBuffer,true);
  assert.equal(health.trends.restingHR.length,30);
  assert.equal(health.trends.restingHR[0].value,55);
  const transcriptBytes=readFileSync(new URL('./fixtures/web-transcript.lzfse',import.meta.url));
  const transcriptBuffer=transcriptBytes.buffer.slice(transcriptBytes.byteOffset,transcriptBytes.byteOffset+transcriptBytes.byteLength);
  const transcript=decodePacked(transcriptBuffer,false);
  assert.equal(transcript.words.length,3000);
  assert.equal(transcript.words[2999].text,'word2999');
  const plain=new TextEncoder().encode(JSON.stringify({ok:true,items:[1,2,3]}));
  assert.deepEqual(decodePacked(plain.buffer,true),{ok:true,items:[1,2,3]});
  assert.throws(()=>decodePacked(new Uint8Array([1,2,3,4]).buffer,false));
  const badMarked=new Uint8Array([...new TextEncoder().encode('LZFSE1'),1,2,3,4]);
  assert.throws(()=>decodePacked(badMarked.buffer,true));
  const badJson=new TextEncoder().encode('{not-json');
  assert.throws(()=>decodePacked(badJson.buffer,true));
});

test('web: agenda reads only the signed-in account’s calendars, skips cancelled events, and retains no event data',async()=>{
  const {s,get,who}=await fixture();
  s.google.person('ann-grant','ann-sub','ann@example.com','ann-refresh');
  await s.signIn('ann-grant',device('phone-ann-0001'));
  s.google.calendars.set('ann-refresh',[{id:'ann-cal',summary:'Personal',selected:true},{id:'hidden-cal',summary:'Hidden',hidden:true}]);
  s.google.events.set('ann-cal',[{id:'event',summary:'A private meeting',start:{dateTime:'2026-10-15T14:00:00Z'},end:{dateTime:'2026-10-15T15:00:00Z'},location:'Office'}, {id:'cancelled',summary:'Gone',status:'cancelled'}]);
  s.google.person('bob-grant','bob-sub','bob@example.com','bob-refresh');
  await s.signIn('bob-grant',device('phone-bob-0001'));
  const response=await get(`/app/api/calendar?from=${START}&to=${START+DAY}`);
  assert.equal(response.status,200);const body=await response.json();
  assert.equal(body.events.length,1);assert.equal(body.events[0].title,'A private meeting');assert.equal(body.events[0].email,'ann@example.com');
  assert.deepEqual(body.unavailable,[]);assert.equal(response.headers.get('cache-control'),'no-store');
  assert.deepEqual(s.google.listCalls.map(c=>c.calendarId),['ann-cal']);
  assert.equal(await s.count('event_state'),0);
  assert.equal((await s.db.first('SELECT account_id FROM google_links WHERE sub = ?', 'ann-sub')).account_id,who.account.id);
});

test('web: Google identity and moved occurrence fields survive the real agenda request', async () => {
  const {s,get}=await fixture();
  s.google.person('ann-grant','ann-sub','ann@example.com','ann-refresh');
  await s.signIn('ann-grant',device('phone-ann-0001'));
  s.google.calendars.set('ann-refresh',[{id:'ann-cal',summary:'Personal',primary:true,accessRole:'owner'}]);
  const base={summary:'Same title',start:{dateTime:new Date(START).toISOString()},end:{dateTime:new Date(START+3_600_000).toISOString()}};
  s.google.events.set('ann-cal',[
    {...base,id:'one',iCalUID:'one'}, {...base,id:'copy',iCalUID:'one',summary:'Renamed invitation'},
    {...base,id:'unrelated',iCalUID:'two'},
    ...[1,2].map(day=>({...base,id:`moved-${day}`,iCalUID:'series',recurringEventId:'series',
      originalStartTime:{dateTime:new Date(START-day*DAY).toISOString()}})),
  ]);
  const list=s.google.listEvents.bind(s.google);
  s.google.listEvents=async(access,id,params)=>{
    const result=await list(access,id,params);
    const names=new Set(params.fields.match(/[A-Za-z]+/g));
    return {...result,events:result.events.map(e=>Object.fromEntries(Object.entries(e).filter(([key])=>names.has(key))))};
  };
  const response=await get(`/app/api/calendar?from=${START}&to=${START+DAY}`);
  assert.equal(response.status,200);
  const body=await response.json();
  assert.equal(body.events.length,4,'one invitation copy folds; unrelated and moved instances remain');
  const request=s.google.listCalls.at(-1);
  for(const field of ['iCalUID','originalStartTime','organizer','attachments'])
    assert.match(request.fields,new RegExp(`\\b${field}\\b`),`Google must return ${field}`);
});

test('web: agenda reports missing connections and bounds its time range',async()=>{
  const {s,get}=await fixture();
  const body=await(await get(`/app/api/calendar?from=${START}&to=${START+DAY}`)).json();
  assert.deepEqual(body.events,[]);assert.deepEqual(body.unavailable,[{email:'ann@example.com',reason:'reconnect'}]);
  for(const query of ['',`from=${START}&to=${START+9*DAY}`,`from=${START}&to=${START-1}`,`from=oops&to=${START}`,`from=${START+400*DAY}&to=${START+401*DAY}`]) {
    assert.equal((await get(`/app/api/calendar?${query}`)).status,400);
  }
  assert.equal((await s.app.request(`/app/api/calendar?from=${START}&to=${START+DAY}`)).status,401);
});

test('app domain: root and legacy redirects, browser-bound one-time handoff, cookie isolation and logout origin',async()=>{
  const s=setup({config:{publicUrl:'https://api.service.test',webUrl:'https://app.service.test'}});
  s.google.person('ann','ann-sub','ann@example.com',null);await s.signIn('ann',device('phone-ann-domain'));
  const root=await s.app.request('https://app.service.test/');assert.equal(root.status,200);assert.match(await root.text(),/name="app-home" content="\/"/);
  assert.equal((await s.app.request('https://api.service.test/app/')).headers.get('location'),'https://app.service.test/');
  assert.equal((await s.app.request('https://api.service.test/')).status,404);
  const page=await(await s.app.request('https://app.service.test/')).text();assert.doesNotMatch(page,/YOUR BANANA|YOUR SPACE, ON THE WEB/);
  async function handoff(){
    const start=await s.app.request('https://app.service.test/app/auth/google');
    const appNonce=start.headers.get('set-cookie').split(';')[0];
    const atApi=await s.app.request(start.headers.get('location'));
    const apiNonce=atApi.headers.get('set-cookie').split(';')[0],google=new URL(atApi.headers.get('location'));
    assert.equal(google.searchParams.get('redirect_uri'),'https://api.service.test/v1/google/callback');
    const callback=await s.app.request(`https://api.service.test/v1/google/callback?${new URLSearchParams({state:google.searchParams.get('state'),code:'ann'})}`,{headers:{cookie:apiNonce}});
    return {url:callback.headers.get('location'),appNonce};
  }
  const flow=await handoff();assert.ok(flow.url.startsWith('https://app.service.test/app/auth/complete?code='));
  assert.equal(await s.count('sessions',"kind = 'web'"),0);
  const stolen=await s.app.request(flow.url);assert.match(stolen.headers.get('location'),/error=expired/,'a handoff from another browser cannot sign you in');
  const finish=await s.app.request(flow.url,{headers:{cookie:flow.appNonce}});assert.equal(finish.headers.get('location'),'https://app.service.test/');
  const cookie=finish.headers.getSetCookie().find(c=>c.startsWith('__Host-banana-web=')).split(';')[0];
  const replay=await s.app.request(flow.url,{headers:{cookie:flow.appNonce}});assert.match(replay.headers.get('location'),/error=expired/);
  assert.equal((await s.app.request('https://app.service.test/app/api/account',{headers:{cookie}})).status,200);
  assert.equal((await s.app.request('https://app.service.test/app/auth/logout',{method:'POST',headers:{cookie,origin:'https://api.service.test'}})).status,403);
  assert.equal((await s.app.request('https://app.service.test/app/auth/logout',{method:'POST',headers:{cookie,origin:'https://app.service.test'}})).status,204);
  const expired=await handoff();s.advance(61_000);assert.match((await s.app.request(expired.url,{headers:{cookie:expired.appNonce}})).headers.get('location'),/error=expired/);
});


test('web: calendar controls patch the synced native snapshot atomically and notify every device', async () => {
  const {s, get, put, auth, space} = await fixture();
  s.google.person('ann-grant','ann-sub','ann@example.com','ann-refresh');
  await s.signIn('ann-grant',device('phone-ann-0001'));
  const choices = await (await get('/app/api/calendars')).json();
  const id = choices.accounts[0].calendars[0].id;
  assert.equal(choices.ready, false);
  const edit = (body, origin='https://service.test', cookie=auth.cookie) => s.app.request('/app/api/calendars', {
    method:'PUT', headers:{cookie,Origin:origin,'Content-Type':'application/json'},body:JSON.stringify(body)});
  const change = {calendarID:id, preference:'notifications', enabled:false};
  assert.equal((await edit(change)).status,409);
  await put('core.smartSettings','smart-settings',{v:{updatedAt:1,calendarIDsAreGoogle:true,excludedCalendars:[],
    settings:{weekStartWeekday:1,mutedCalendarIDs:[],excludedCalendarIDs:[],futureSetting:{keep:true}}}});
  assert.equal((await edit(change,'https://evil.test')).status,403);
  assert.equal((await edit(change,'https://service.test','')).status,401);
  assert.equal((await edit({...change,calendarID:'someone-else'})).status,404);
  assert.equal((await edit({...change,preference:'futureSetting'})).status,400);
  assert.equal((await edit(change)).status,200);
  assert.equal((await edit({calendarID:id,preference:'included',enabled:false})).status,200);
  let record=await s.deps.spaces.get(space).read('core.smartSettings','smart-settings');
  assert.deepEqual(record.v.settings.mutedCalendarIDs,[id]);
  assert.equal(record.v.settings.excludedCalendarIDs.length,1);
  assert.equal(record.v.settings.weekStartWeekday,1);
  assert.deepEqual(record.v.settings.futureSetting,{keep:true});
  assert.ok(record.v.updatedAt>1);
  assert.equal((await edit({calendarID:id,preference:'included',enabled:true})).status,200);
  record=await s.deps.spaces.get(space).read('core.smartSettings','smart-settings');
  assert.deepEqual(record.v.settings.excludedCalendarIDs,[]);
  assert.deepEqual(record.v.settings.mutedCalendarIDs,[id], 'Re-enabling must preserve a mute');
  const native=await s.deps.spaces.get(space).sync({platform:'mac',device:'other',now:s.now(),since:0});
  assert.deepEqual(native.answer.changes.find(r=>r.type==='core.smartSettings').fields.v,record.v);
  const result=await (await get('/app/api/calendars')).json();
  assert.equal(result.accounts[0].calendars[0].included,true);
  assert.equal(result.accounts[0].calendars[0].notifications,false);
});


test('calendar choices apply to booking availability too; muting does not change busy time', async () => {
  const {s,who}=await fixture();
  s.google.person('ann-grant','ann-sub','ann@example.com','ann-refresh');
  await s.signIn('ann-grant',device('phone-ann-0001'));
  s.google.calendars.set('ann-refresh',[{id:'mine',summary:'Personal',accessRole:'owner',dataOwner:'ann@example.com'},{id:'wife',summary:'Family',accessRole:'reader'}]);
  for(const id of ['mine','wife']) s.google.events.set(id,[{id:'event',start:{dateTime:new Date(s.now()+3600000).toISOString()},end:{dateTime:new Date(s.now()+7200000).toISOString()}}]);
  const vault=createVault(s.deps.config.tokenKey,s.deps.random);
  const read=settings=>readBusy(s.deps,vault,who.account.id,{from:s.now(),to:s.now()+DAY,settings:{v:settings}});
  const defaults=await read({calendarIDsAreGoogle:true,settings:{}});
  assert.deepEqual(defaults.calendars.map(c=>c.id),['mine']);
  assert.equal(defaults.busy.length,1,'Shared visibility alone does not block the host');
  const muted=await read({calendarIDsAreGoogle:true,settings:{mutedCalendarIDs:['wife'],calendarBlockingOverrides:{wife:true}}});
  assert.deepEqual(muted.calendars.map(c=>c.id).sort(),['mine','wife']);assert.equal(muted.busy.length,2);
  const excluded=await read({calendarIDsAreGoogle:true,settings:{excludedCalendarIDs:[calendarInfoID('wife')]}});
  assert.deepEqual(excluded.calendars.map(c=>c.id),['mine']);assert.equal(excluded.busy.length,1);
  const names=[{sourceTitle:'ann@example.com',calendarTitle:'Family'}];
  assert.equal((await read({calendarIDsAreGoogle:true,excludedCalendars:names,settings:{excludedCalendarIDs:[],calendarBlockingOverrides:{wife:true}}})).calendars.length,2,'Stale legacy names cannot undo re-enabling');
  assert.equal((await read({excludedCalendars:names})).calendars.length,1,'Legacy snapshots still migrate by name');
});

test('web status: actual content only, opaque version, no payload reads or provider calls',async()=>{
  const {s,get,put,who}=await fixture();
  const status=async()=>{const r=await get('/app/api/status');assert.equal(r.headers.get('cache-control'),'no-store');return r.json();};
  assert.equal((await s.app.request('/app/api/status')).status,401);
  const first=await status();assert.match(first.contentVersion,/^[0-9a-f]{64}$/);
  assert.equal((await(await get('/app/api/account')).json()).contentVersion,first.contentVersion);
  await put('plan.routine','status-routine',{name:'Morning'});const added=await status();assert.notEqual(added.contentVersion,first.contentVersion);
  s.advance(1000);await put('plan.routine','status-routine',{name:'Morning'});assert.equal((await status()).contentVersion,added.contentVersion);
  await s.call('POST','/v2/sync',{session:who.session,body:{device:'phone-ann-0001',changes:[]}});
  assert.equal((await status()).contentVersion,added.contentVersion);
  s.advance(1000);await put('plan.routine','status-routine',{name:'Evening'});assert.notEqual((await status()).contentVersion,added.contentVersion);
  const before=s.google.listCalls.length;
  const originalGet=s.deps.spaces.get.bind(s.deps.spaces),calls=[];
  s.deps.spaces.get=id=>new Proxy(originalGet(id),{get(target,key){const value=target[key];return typeof value==='function'?(...args)=>{calls.push(key);return value.apply(target,args);}:value;}});
  await status();assert.equal(s.google.listCalls.length,before);assert.deepEqual(calls,['webStatus']);
});

test('web: the owner reads what the space holds (sizes only) with ?usage=1; it is not in the plain answer and is paced',async()=>{
  const f=await fixture();
  await f.put('notes.voiceNote','n1',{title:'One'});
  assert.equal('usage' in await (await f.get('/app/api/account')).json(),false);
  const u=(await (await f.get('/app/api/account?usage=1')).json()).usage;
  assert.equal(u.records['notes.voiceNote'].count,1);
  assert.deepEqual([u.blobs,u.unnamed,u.trash],[{}, {count:0,bytes:0}, {waiting:0,moved:0}]);
  assert.equal(JSON.stringify(u).includes('One'),false,'sizes only, never content');
  let last;for(let i=0;i<8;i++)last=await f.get('/app/api/account?usage=1');
  assert.equal(last.status,429);
  assert.equal((await f.get('/app/api/account')).status,200);
});

test("disconnect retires the owner's web cookie even when native account recovery is available",async()=>{
  const {s,who,get} = await fixture();
  assert.equal((await get('/app/api/account')).status,200);
  assert.equal((await s.call('DELETE','/v1/google',{session:who.session,body:{email:'ann@example.com'}})).status,204);
  assert.equal((await get('/app/api/account')).status,401);
  assert.equal((await s.call('GET','/v1/account',{session:who.session})).status,200);
});

test('web sign-in uses PKCE: the challenge is in the request, the verifier stays in the browser cookie and reaches the token exchange',async()=>{
  const {s,auth}=await fixture();
  const challenge=auth.redirect.searchParams.get('code_challenge');
  assert.equal(auth.redirect.searchParams.get('code_challenge_method'),'S256');
  assert.match(challenge,/^[A-Za-z0-9_-]{43}$/);
  const seen=[],exchange=s.google.exchangeCode.bind(s.google);
  s.google.exchangeCode=async(code,options)=>{seen.push(options);return exchange(code,options);};
  const start=await s.app.request('/app/auth/google');
  const google=new URL(start.headers.get('location')),cookie=start.headers.get('set-cookie').split(';')[0];
  const state=google.searchParams.get('state');
  assert.doesNotMatch(Buffer.from(state.split('.')[0],'base64url').toString(),new RegExp(cookie.split('.')[1]),'the verifier is never in the state');
  const end=await s.app.request(`/v1/google/callback?${new URLSearchParams({state,code:'ann'})}`,{headers:{cookie}});
  assert.equal(end.status,303);assert.doesNotMatch(end.headers.get('location'),/error/);
  const verifier=seen[0].codeVerifier;
  assert.match(verifier,/^[A-Za-z0-9_-]{43,128}$/);
  const digest=Buffer.from(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(verifier))).toString('base64url');
  assert.equal(digest,google.searchParams.get('code_challenge'));
  const again=await s.app.request('/app/auth/google');
  const nonceOnly=again.headers.get('set-cookie').split(';')[0].split('.')[0];
  const stripped=await s.app.request(`/v1/google/callback?${new URLSearchParams({state:new URL(again.headers.get('location')).searchParams.get('state'),code:'ann'})}`,{headers:{cookie:nonceOnly}});
  assert.match(stripped.headers.get('location'),/error=expired/);
  const nonce='n'.repeat(43);
  const legacy=await createSigner(s.deps.config.tokenKey).seal('web-login',{n:nonce},s.now()+600_000);
  const old=await s.app.request(`/v1/google/callback?${new URLSearchParams({state:legacy,code:'ann'})}`,{headers:{cookie:`__Host-banana-web-login=${nonce}`}});
  assert.doesNotMatch(old.headers.get('location'),/error/);
  assert.equal(seen.at(-1).codeVerifier,undefined);
});

test('a new web sign-in ends the session the browser held before, on both sign-in paths',async()=>{
  const {s,auth}=await fixture();
  const hash=async cookie=>sha256Hex(cookie.split('=')[1]);
  const before=await hash(auth.cookie);
  const start=await s.app.request('/app/auth/google');
  const nonce=start.headers.get('set-cookie').split(';')[0];
  const end=await s.app.request(`/v1/google/callback?${new URLSearchParams({state:new URL(start.headers.get('location')).searchParams.get('state'),code:'ann'})}`,{headers:{cookie:`${nonce}; ${auth.cookie}`}});
  assert.equal(end.status,303);
  assert.equal(await s.count('sessions','token_hash = ?',before),0);
  assert.equal(await s.count('sessions',"kind = 'web'"),1);
  const d=setup({config:{publicUrl:'https://api.service.test',webUrl:'https://app.service.test'}});
  d.google.person('ann','ann-sub','ann@example.com',null);await d.signIn('ann',device('phone-ann-handoff'));
  async function signIn(held=''){
    const start=await d.app.request('https://app.service.test/app/auth/google');
    const appNonce=start.headers.get('set-cookie').split(';')[0];
    const atApi=await d.app.request(start.headers.get('location'));
    const google=new URL(atApi.headers.get('location'));
    const callback=await d.app.request(`https://api.service.test/v1/google/callback?${new URLSearchParams({state:google.searchParams.get('state'),code:'ann'})}`,{headers:{cookie:atApi.headers.get('set-cookie').split(';')[0]}});
    const finish=await d.app.request(callback.headers.get('location'),{headers:{cookie:[appNonce,held].filter(Boolean).join('; ')}});
    return finish.headers.getSetCookie().find(c=>c.startsWith('__Host-banana-web=')).split(';')[0];
  }
  const first=await signIn();
  await d.db.run("UPDATE sessions SET created_at = ? WHERE token_hash = ?",d.now()-31*DAY,await hash(first));
  const second=await signIn(first);
  assert.equal(await d.count('sessions','token_hash = ?',await hash(first)),0);
  assert.equal(await d.count('sessions',"kind = 'web'"),1);
  assert.equal((await d.app.request('https://app.service.test/app/api/account',{headers:{cookie:second}})).status,200);
});

test('web: /app/api/records validates window parameters, honors Health consent, and serves 1-day/7-day windows over 2,000 records in 1 request',async()=>{
  const {s,space,get,put}=await fixture();
  const stub=s.deps.spaces.get(space);
  await stub.setConsent('health',{version:'1',at:START});
  for(const bad of [
    '/app/api/records?type=food.meal&from=abc&to=100',
    '/app/api/records?type=food.meal&from=&to=100',
    '/app/api/records?type=food.meal&from=200&to=100',
    '/app/api/records?type=food.meal&from=100&to=100',
    '/app/api/records?type=food.meal&fromDay=2026-10-01&toDay=2026-10-02',
    '/app/api/records?type=plan.override&fromDay=2026-13-01&toDay=2026-13-02',
    '/app/api/records?type=plan.override&fromDay=2026-02-30&toDay=2026-03-01',
    '/app/api/records?type=plan.override&fromDay=2026-10-05&toDay=2026-10-01',
    '/app/api/records?type=plan.override&from=100&to=200',
    '/app/api/records?type=plan.routine&from=100&to=200',
    '/app/api/records?type=food.myFood&fromDay=2026-10-01&toDay=2026-10-02',
  ])assert.equal((await get(bad)).status,400,bad);

  const base=Date.UTC(2026,9,19,12,0,0);
  const batch=[];
  for(let i=0;i<2000;i++){
    const ts=base-Math.floor(i/3)*DAY+(i%3)*3_600_000;
    const d=new Date(ts);
    const ymd=`${d.getUTCFullYear()}${String(d.getUTCMonth()+1).padStart(2,'0')}${String(d.getUTCDate()).padStart(2,'0')}`;
    const c=`${s.now()}.0000.phone`;
    batch.push({type:'food.meal',id:`m-${String(i).padStart(4,'0')}`,set:{date:ts,name:`Meal ${i}`},clocks:{date:c,name:c}});
    batch.push({type:'food.dose',id:`d-${String(i).padStart(4,'0')}`,set:i%10===0?{date:ts,status:'taken'}:{day:ymd,date:ts,status:'taken'},clocks:i%10===0?{date:c,status:c}:{day:c,date:c,status:c}});
  }
  for(let i=0;i<batch.length;i+=500)await stub.sync({platform:'iphone',device:'phone-ann-0001',now:s.now(),changes:batch.slice(i,i+500)});
  await put('plan.override','r|main|2026-10-18',{completed:{at:base-DAY}});
  await put('plan.override','r|main|2026-10-19',{completed:{at:base}});
  await put('plan.override','r|main|2026-10-20',{completed:{at:base+DAY}});

  const dayStart=Date.UTC(2026,9,19,0,0,0),dayEnd=dayStart+DAY,weekStart=dayStart-6*DAY;
  const mealDay=await(await get(`/app/api/records?type=food.meal&from=${dayStart}&to=${dayEnd}`)).json();
  assert.equal(mealDay.next,null);assert.equal(mealDay.records.length,3);
  const mealWeek=await(await get(`/app/api/records?type=food.meal&from=${weekStart}&to=${dayEnd}`)).json();
  assert.equal(mealWeek.next,null);assert.equal(mealWeek.records.length,21);

  const doseDay=await(await get(`/app/api/records?type=food.dose&fromDay=2026-10-19&toDay=2026-10-19&from=${dayStart}&to=${dayEnd}`)).json();
  assert.equal(doseDay.next,null);assert.equal(doseDay.records.length,3);
  const doseWeek=await(await get(`/app/api/records?type=food.dose&fromDay=2026-10-13&toDay=2026-10-19&from=${weekStart}&to=${dayEnd}`)).json();
  assert.equal(doseWeek.next,null);assert.equal(doseWeek.records.length,21);

  const overrideDay=await(await get('/app/api/records?type=plan.override&fromDay=2026-10-19&toDay=2026-10-19')).json();
  assert.equal(overrideDay.next,null);assert.deepEqual(overrideDay.records.map(r=>r.id),['r|main|2026-10-19']);

  await stub.withdrawConsent('health');
  assert.deepEqual((await(await get(`/app/api/records?type=food.meal&from=${dayStart}&to=${dayEnd}`)).json()).records,[]);
  assert.deepEqual((await(await get(`/app/api/records?type=food.dose&fromDay=2026-10-19&toDay=2026-10-19&from=${dayStart}&to=${dayEnd}`)).json()).records,[]);
});

test('web: skip-link targets are programmatically focusable and sidebar status reflows on narrow screens', () => {
  const html = page();
  assert.match(html, /<main class="welcome" id="welcome" tabindex="-1">/);
  assert.match(html, /<div id="shared-home" tabindex="-1" hidden><\/div>/);
  assert.match(html, /<main id="main" tabindex="-1">/);
  const css = readFileSync(new URL('../public/app/assets/app.css', import.meta.url), 'utf8');
  assert.doesNotMatch(css, /\.sidebar-bottom[^{]*\{[^}]*display\s*:\s*none/);
  assert.match(css, /@media\(max-width:760px\)\{[^{}]*(?:\{[^{}]*\}[^{}]*)*\.sidebar-bottom\{[^}]*display:flex;flex-wrap:wrap;[^}]*gap:4px 12px/);
});

test('web: OAuth error redirects preserve validated share destinations on single-domain sign-in', async () => {
  const share = 'AbCdEfGhIjKlMnOpQrStUv';
  const unconfigured = setup({ config: { googleClientId: '' } });
  const missingConfig = await unconfigured.app.request(`/app/auth/google?share=${share}`);
  assert.equal(missingConfig.status, 303);
  assert.equal(missingConfig.headers.get('location'), `https://service.test/share/${share}?error=unavailable`);
  const invalidShare = await unconfigured.app.request('/app/auth/google?share=..%2Fevil');
  assert.equal(invalidShare.status, 303);
  assert.equal(invalidShare.headers.get('location'), 'https://service.test/app/?error=unavailable');

  const { s } = await fixture();
  s.google.person('other', 'other-sub', 'other@example.com');
  async function startShare() {
    const start = await s.app.request(`/app/auth/google?share=${share}`);
    const state = new URL(start.headers.get('location')).searchParams.get('state');
    const cookie = start.headers.get('set-cookie').split(';')[0];
    return { state, cookie };
  }

  let flow = await startShare();
  let r = await s.app.request(`/v1/google/callback?${new URLSearchParams({ state: flow.state, code: 'other' })}`, { headers: { cookie: flow.cookie } });
  assert.equal(r.status, 303);
  assert.equal(r.headers.get('location'), `https://service.test/share/${share}?error=no_account`);

  flow = await startShare();
  r = await s.app.request(`/v1/google/callback?${new URLSearchParams({ state: flow.state, error: 'access_denied' })}`, { headers: { cookie: flow.cookie } });
  assert.equal(r.status, 303);
  assert.equal(r.headers.get('location'), `https://service.test/share/${share}?error=cancelled`);

  flow = await startShare();
  r = await s.app.request(`/v1/google/callback?${new URLSearchParams({ state: flow.state, code: 'ann' })}`, { headers: { cookie: '__Host-banana-web-login=wrong.nonce' } });
  assert.equal(r.status, 303);
  assert.equal(r.headers.get('location'), `https://service.test/share/${share}?error=expired`);

  const originalExchange = s.google.exchangeCode.bind(s.google);
  s.google.exchangeCode = async () => { throw new GoogleRefused('refused'); };
  flow = await startShare();
  r = await s.app.request(`/v1/google/callback?${new URLSearchParams({ state: flow.state, code: 'ann' })}`, { headers: { cookie: flow.cookie } });
  assert.equal(r.status, 303);
  assert.equal(r.headers.get('location'), `https://service.test/share/${share}?error=refused`);

  s.google.exchangeCode = async () => { throw new Error('network down'); };
  flow = await startShare();
  r = await s.app.request(`/v1/google/callback?${new URLSearchParams({ state: flow.state, code: 'ann' })}`, { headers: { cookie: flow.cookie } });
  assert.equal(r.status, 303);
  assert.equal(r.headers.get('location'), `https://service.test/share/${share}?error=unavailable`);

  s.google.exchangeCode = originalExchange;
  const originalBatch = s.deps.db.batch.bind(s.deps.db);
  s.deps.db.batch = async () => [{ changes: 0 }];
  flow = await startShare();
  r = await s.app.request(`/v1/google/callback?${new URLSearchParams({ state: flow.state, code: 'ann' })}`, { headers: { cookie: flow.cookie } });
  assert.equal(r.status, 303);
  assert.equal(r.headers.get('location'), `https://service.test/share/${share}?error=expired`);
  s.deps.db.batch = originalBatch;
});

test('app domain: OAuth callback and handoff errors preserve validated share destinations', async () => {
  const share = 'ZyXwVuTsRqPoNmLkJiHgFe';
  const unconfigured = setup({ config: { publicUrl: 'https://api.service.test', webUrl: 'https://app.service.test', googleClientId: '' } });
  const missingConfig = await unconfigured.app.request(`https://app.service.test/app/auth/google?share=${share}`);
  assert.equal(missingConfig.status, 303);
  assert.equal(missingConfig.headers.get('location'), `https://app.service.test/share/${share}?error=unavailable`);

  const s = setup({ config: { publicUrl: 'https://api.service.test', webUrl: 'https://app.service.test' } });
  s.google.person('ann', 'ann-sub', 'ann@example.com', null);
  await s.signIn('ann', device('phone-ann-share-err'));
  s.google.person('other', 'other-sub', 'other@example.com', null);

  async function startTwoDomain() {
    const start = await s.app.request(`https://app.service.test/app/auth/google?share=${share}`);
    const appNonce = start.headers.get('set-cookie').split(';')[0];
    const atApi = await s.app.request(start.headers.get('location'));
    const apiNonce = atApi.headers.get('set-cookie').split(';')[0];
    const state = new URL(atApi.headers.get('location')).searchParams.get('state');
    return { appNonce, apiNonce, state };
  }

  let flow = await startTwoDomain();
  let r = await s.app.request(`https://api.service.test/v1/google/callback?${new URLSearchParams({ state: flow.state, code: 'other' })}`, { headers: { cookie: flow.apiNonce } });
  assert.equal(r.status, 303);
  assert.equal(r.headers.get('location'), `https://app.service.test/share/${share}?error=no_account`);

  flow = await startTwoDomain();
  r = await s.app.request(`https://api.service.test/v1/google/callback?${new URLSearchParams({ state: flow.state, error: 'access_denied' })}`, { headers: { cookie: flow.apiNonce } });
  assert.equal(r.status, 303);
  assert.equal(r.headers.get('location'), `https://app.service.test/share/${share}?error=cancelled`);

  const originalExchange = s.google.exchangeCode.bind(s.google);
  s.google.exchangeCode = async () => { throw new GoogleRefused('refused'); };
  flow = await startTwoDomain();
  r = await s.app.request(`https://api.service.test/v1/google/callback?${new URLSearchParams({ state: flow.state, code: 'ann' })}`, { headers: { cookie: flow.apiNonce } });
  assert.equal(r.status, 303);
  assert.equal(r.headers.get('location'), `https://app.service.test/share/${share}?error=refused`);

  s.google.exchangeCode = async () => { throw new Error('provider down'); };
  flow = await startTwoDomain();
  r = await s.app.request(`https://api.service.test/v1/google/callback?${new URLSearchParams({ state: flow.state, code: 'ann' })}`, { headers: { cookie: flow.apiNonce } });
  assert.equal(r.status, 303);
  assert.equal(r.headers.get('location'), `https://app.service.test/share/${share}?error=unavailable`);
  s.google.exchangeCode = originalExchange;

  flow = await startTwoDomain();
  const handoff = await s.app.request(`https://api.service.test/v1/google/callback?${new URLSearchParams({ state: flow.state, code: 'ann' })}`, { headers: { cookie: flow.apiNonce } });
  const completeUrl = handoff.headers.get('location');
  assert.ok(completeUrl.startsWith('https://app.service.test/app/auth/complete?code='));

  const mismatch = await s.app.request(completeUrl, { headers: { cookie: '__Host-banana-web-login=other-browser' } });
  assert.equal(mismatch.status, 303);
  assert.equal(mismatch.headers.get('location'), `https://app.service.test/share/${share}?error=expired`);

  await s.db.run("UPDATE google_links SET status = 'unlinked' WHERE sub = ?", 'ann-sub');
  const insertFailed = await s.app.request(completeUrl, { headers: { cookie: flow.appNonce } });
  assert.equal(insertFailed.status, 303);
  assert.equal(insertFailed.headers.get('location'), `https://app.service.test/share/${share}?error=expired`);
});
