import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {calendarAgenda,calendarSettings,includesCalendar,normalizedTitle,flightDestination,mirrorID,sourceKey} from '../src/web/calendar.js';
import {visibleDays,eventOnDay,layoutEvents,calendarEventHeight,calendarEventStates,calendarEventLabel,allDayEventText,authoredEvents} from '../public/app/assets/plan-model.js';
const cal=(id='personal',overrides={})=>{const accessRole=overrides.accessRole??'owner';return {id,summary:id,accessRole,...(accessRole==='owner'?{dataOwner:'me@example.com'}:{}),...overrides};};
const event=(id='one',overrides={})=>({id,summary:'Design review',start:{dateTime:'2026-10-05T15:00:00Z'},end:{dateTime:'2026-10-05T16:00:00Z'},...overrides});
const fetched=(e,calendar=cal())=>({event:e,calendar,email:'me@example.com'});
const build=(events,settings)=>calendarAgenda(events,settings);

test('native agenda parity: every Banana variant’s titled block is excluded; standalone owned Busy/Private/Reserved show while untitled stays hidden',()=>{
  const a=['banana','banana-beta','quarters'].map(v=>fetched(event(v,{summary:'Travel home',extendedProperties:{private:{bananaVariant:v,bananaItemID:'travel-42'}}})));
  assert.deepEqual(build(a),[]);
  assert.equal(build([fetched(event('other',{extendedProperties:{private:{bananaVariant:'another-app',bananaItemID:'x'}}}))]).length,1);
  assert.equal(build([fetched(event('incomplete',{extendedProperties:{private:{bananaVariant:'banana'}}}))]).length,1);
  for(const summary of ['Busy','Private','Reserved']){
    const rows=build([fetched(event(`own-${summary}`,{summary}))]);
    assert.equal(rows.length,1,summary);
    assert.equal(rows[0].title,summary);
  }
  assert.equal(build([fetched(event('coexists-own',{summary:'Busy'})),fetched(event('coexists-shared',{summary:'Busy'}),cal('partner@example.com',{accessRole:'reader',dataOwner:'partner@example.com'}))]).length,2);
  const collapsed=build([fetched(event('b1',{summary:'Busy',iCalUID:'uid-1'}),cal('personal')),fetched(event('b2',{summary:'Busy',iCalUID:'uid-2'}),cal('work'))]);
  assert.equal(collapsed.length,1);
  assert.equal(collapsed[0].title,'Busy');
  assert.deepEqual(collapsed[0].alsoOn.map(c=>c.calendarID),['work']);
  const shadowed=build([fetched(event('real',{summary:'Dentist',iCalUID:'dentist-uid'}),cal('personal')),fetched(event('dup-busy',{summary:'Busy',iCalUID:'dup-uid'}),cal('work'))]);
  assert.deepEqual(shadowed.map(r=>r.title),['Dentist']);
});
test('native agenda parity: untitled solo owned events stay hidden while untitled with human guests shows',()=>{
  for(const summary of ['', '   ', undefined])assert.equal(build([fetched(event('p',{summary}))]).length,0,String(summary));
  assert.equal(build([fetched(event('invite',{summary:'Busy',attendees:[{self:true,responseStatus:'accepted'},{email:'friend@example.com'}]}))]).length,1);
  assert.equal(build([fetched(event('guest-untitled',{summary:'',attendees:[{email:'friend@example.com'}]}))])[0].title,'your meeting');
  assert.equal(build([fetched(event('room',{summary:'',attendees:[{email:'room@resource.calendar.google.com'}]}))]).length,0);
});
test('native agenda parity: declined, cancelled and invalid times are hidden; free events still show',()=>{
  const declined=event('declined',{attendees:[{self:true,responseStatus:'declined'}]});
  assert.equal(build([fetched(declined),fetched(event('cancelled',{status:'cancelled'})),fetched(event('broken',{end:{dateTime:'2026-10-05T14:00:00Z'}}))]).length,0);
  const free=build([fetched(event('dinner',{transparency:'transparent'}))]);assert.equal(free.length,1);assert.equal(free[0].showsAsFree,true);
});
test('native agenda parity: one invitation across accounts keeps the richer copy and remembers every calendar',()=>{
  const rows=build([fetched(event('bare'),cal('a')),fetched(event('rich',{location:'HQ 4th floor',attendees:[{email:'friend@example.com'}]}),cal('b'))]);
  assert.equal(rows.length,1);assert.equal(rows[0].id,'rich');assert.equal(rows[0].location,'HQ 4th floor');assert.deepEqual(rows[0].alsoOn.map(c=>c.calendarID),['a']);
});
test('native agenda parity: scheduling prefixes and leading symbols collapse, but different meetings at the same time stay',()=>{
  assert.equal(normalizedTitle(' 📅 Re: nope'),'re: nope');
  assert.equal(normalizedTitle('Re: Fwd: Accepted: 🗓 Design review'),'design review');
  const a=build([fetched(event('bare'),cal('a')),fetched(event('prefixed',{summary:'Accepted: Design review'}),cal('b')),fetched(event('dentist',{summary:'Dentist'}),cal('c'))]);
  assert.equal(a.length,2);assert.deepEqual(a.map(e=>e.title),['Design review','Dentist']);
});
test('native agenda parity: flight copies key by destination with the native confidence gate',()=>{
  assert.equal(flightDestination('EWR → MIA'),'MIA');assert.equal(flightDestination('United flight to Miami'),'MIA');
  assert.equal(flightDestination('Flight to Miami'),null);assert.equal(flightDestination('MIA sync','https://zoom.us/x'),null);
  assert.equal(flightDestination('JAN-MAR'),null);assert.equal(flightDestination('Talk to Jackson about the Delta flight'),null);
  const a=build([fetched(event('route',{summary:'UA 123 EWR → MIA'}),cal('a')),fetched(event('city',{summary:'United flight to Miami',location:'Newark EWR'}),cal('b'))]);
  assert.equal(a.length,1);assert.equal(a[0].id,'city');
});
test('native agenda parity: all-day events are visible by default on owned and shared calendars unless hidden',()=>{
  const all=event('trip',{summary:'Day trip',start:{date:'2026-10-05'},end:{date:'2026-10-08'}});
  assert.equal(build([fetched(all)]).length,1);
  assert.equal(build([fetched(all,cal('shared',{accessRole:'reader'}))]).length,1);
  assert.equal(build([fetched(all,cal('shared',{accessRole:'reader'}))],{v:{settings:{allDayHiddenCalendarIDs:['shared']}}}).length,0);
  assert.equal(build([fetched(all,cal('shared',{accessRole:'reader'}))],{v:{settings:{allDayShownCalendarIDs:['shared']}}}).length,1);
  for(const settings of [{allDayHiddenCalendarIDs:['personal']},{allDayHiddenTitles:['day trip']}])assert.equal(build([fetched(all)],{v:{settings}}).length,0);
  assert.equal(build([fetched({...all,eventType:'workingLocation'})]).length,0);
  assert.equal(build([fetched({...all,eventType:'birthday'})],{v:{settings:{showsBirthdays:false}}}).length,0);
});
test('native agenda parity: read exclusions are independent from write-back exclusions and use Google calendar identities',()=>{
  const encoded='google-calendar:'+btoa('personal');
  assert.equal(includesCalendar(cal(),'me@example.com',{v:{settings:{excludedCalendarIDs:[encoded]}}}),false);
  assert.equal(includesCalendar(cal(),'me@example.com',{v:{settings:{writeBackExcludedCalendarIDs:[encoded]}}}),true);
  assert.equal(includesCalendar(cal(),'me@example.com',{v:{excludedCalendars:[{sourceTitle:'Google · me@example.com',calendarTitle:'Personal'}]}}),false);
  assert.equal(includesCalendar(cal(),'me@example.com',{v:{excludedCalendars:[{sourceTitle:'Google · other@example.com',calendarTitle:'Personal'}]}}),true);
});
test('native Day/Week parity: Monday default, synced Sunday start, seven actual dates and next week',()=>{
  assert.equal(calendarSettings(null).weekStartWeekday,2);
  assert.deepEqual(visibleDays('2026-10-07','day'),['2026-10-07']);
  assert.deepEqual(visibleDays('2026-10-07','week'),['2026-10-05','2026-10-06','2026-10-07','2026-10-08','2026-10-09','2026-10-10','2026-10-11']);
  assert.equal(visibleDays('2026-10-07','week',1)[0],'2026-10-04');
  assert.equal(visibleDays('2026-11-01','week',1).at(-1),'2026-11-07');
});
test('Day/Week: all-day end is exclusive, multi-day spans show on each covered date, distinct overlaps get separate lanes',()=>{
  const trip={start:{date:'2026-10-05'},end:{date:'2026-10-08'}};
  assert.equal(eventOnDay(trip,'2026-10-07'),true);assert.equal(eventOnDay(trip,'2026-10-08'),false);
  const rows=layoutEvents([event('one'),event('two',{summary:'Dentist'})],'2026-10-05');
  assert.equal(rows.length,2);assert.equal(rows[0].lanes,2);assert.notEqual(rows[0].lane,rows[1].lane);
});

test('native authored occurrence parity: weekday slots, extra slots, one-off alarm dates, skipped/moved occurrences and manual cues',async()=>{
  const {authoredEvents}=await import('../public/app/assets/plan-model.js');
  const routine={id:'r',fields:{name:'Morning',enabled:true,triggerKind:'time',hour:7,minute:30,weekdays:[2],extraSlots:[{id:'later',hour:10,minute:0,weekdays:[3]}]}};
  const a=authoredEvents({routines:[routine,{id:'manual',fields:{name:'When ready',triggerKind:'manual',hour:12}}],alarms:[{id:'a',fields:{label:'One-off',fire:Date.parse('2026-10-06T11:00:00Z')}}],overrides:[{id:'r|main|2026-10-05',fields:{v:{skip:{}}}}],days:['2026-10-05','2026-10-06']});
  assert.equal(a.length,3);assert.equal(a.find(e=>e.id==='r:main:2026-10-05').skipped,true);assert.ok(a.some(e=>e.id==='r:later:2026-10-06'));assert.equal(a.filter(e=>e.calendar==='Alarm').length,1);assert.ok(!a.some(e=>e.title==='When ready'));
  const moved=authoredEvents({routines:[routine],overrides:[{id:'r|main|2026-10-05',fields:{v:{reschedule:{_0:Date.parse('2026-10-05T12:00:00Z')}}}}],days:['2026-10-05']});
  assert.equal(moved[0].start.dateTime,'2026-10-05T12:00:00.000Z');
});


test('workout routine completion stays visible at its booked time and never completes another day', async()=>{
  const {authoredEvents}=await import('../public/app/assets/plan-model.js');
  const booked=Date.parse('2026-10-05T12:00:00Z'), at=booked+300000;
  const rows=authoredEvents({routines:[{id:'workout',fields:{name:'Workout',enabled:true,triggerKind:'workoutStart',hour:7,minute:0}}],
    overrides:[{id:'workout|main|2026-10-05',fields:{v:{completed:{at,scheduledStart:booked}}}}],days:['2026-10-05','2026-10-06']});
  assert.equal(rows.length,1);assert.equal(rows[0].completed,true);assert.equal(rows[0].skipped,false);
  assert.equal(rows[0].start.dateTime,'2026-10-05T12:00:00.000Z');assert.equal(rows[0].completedAt,at);
});

test('authoredEvents parity: wakeUp, earliestMeeting, self-excluding wake cue, and first-match wakePlan',()=>{
  assert.deepEqual(authoredEvents({routines:[{id:'r',fields:{name:'Any',triggerKind:'time',hour:8,minute:0}}],days:[]}),[]);
  const wakeOne={id:'w1',fields:{name:'Primary wake',enabled:true,triggerKind:'wakeUp',cueType:'wake',hour:6,minute:0,leadMinutes:15}};
  const wakeTwo={id:'w2',fields:{name:'Backup wake',enabled:true,triggerKind:'time',cueType:'wake',hour:7,minute:10}};
  const stretch={id:'stretch',fields:{name:'Stretch',enabled:true,triggerKind:'wakeUp',hour:9,minute:0,leadMinutes:20,weekdays:[2,3]}};
  const earliest={id:'early',fields:{name:'Earliest',enabled:true,triggerKind:'earliestMeeting',hour:8,minute:30}};
  const wakePlan={plan:{days:[
    {date:+new Date('2026-10-05T12:00:00'),wake:+new Date('2026-10-05T06:30:00')},
    {date:+new Date('2026-10-05T18:00:00'),wake:+new Date('2026-10-05T09:45:00')},
  ]}};
  const rows=authoredEvents({routines:[wakeOne,wakeTwo,stretch,earliest],wakePlan,days:['2026-10-05','2026-10-06']});
  const byID=new Map(rows.map(e=>[e.id,e]));
  assert.equal(byID.get('early:main:2026-10-05').start.dateTime,new Date('2026-10-05T06:30:00').toISOString());
  assert.equal(byID.get('early:main:2026-10-06').start.dateTime,new Date('2026-10-06T08:30:00').toISOString());
  assert.equal(byID.get('w1:main:2026-10-05').start.dateTime,new Date('2026-10-05T06:45:00').toISOString());
  assert.equal(byID.get('w1:main:2026-10-06').start.dateTime,new Date('2026-10-06T07:25:00').toISOString());
  assert.equal(byID.get('stretch:main:2026-10-05').start.dateTime,new Date('2026-10-05T06:50:00').toISOString());
  assert.equal(byID.get('stretch:main:2026-10-06').start.dateTime,new Date('2026-10-06T06:20:00').toISOString());
  const soloWake=authoredEvents({routines:[wakeOne],days:['2026-10-06']});
  assert.equal(soloWake.length,1);
  assert.equal(soloWake[0].start.dateTime,new Date('2026-10-06T06:00:00').toISOString());
});

test('authoredEvents parity: calendarMatch midnight lead shifts, multi-day spans, all-day exclusions, and non-contiguous days',()=>{
  const prep={id:'prep',fields:{name:'Prep',enabled:true,triggerKind:'calendarMatch',leadMinutes:30,matchKeywords:['Design','Launch']}};
  const meetings=[
    {id:'late',title:'Design Review',allDay:false,start:{dateTime:new Date('2026-10-06T00:15:00').toISOString()},end:{dateTime:new Date('2026-10-06T01:00:00').toISOString()}},
    {id:'span',title:'Launch Watch',allDay:false,start:{dateTime:new Date('2026-10-05T22:00:00').toISOString()},end:{dateTime:new Date('2026-10-06T02:00:00').toISOString()}},
    {id:'allday',title:'Design Offsite',allDay:true,start:{date:'2026-10-05'},end:{date:'2026-10-07'}},
    {id:'gap',title:'Design Sync',allDay:false,start:{dateTime:new Date('2026-10-07T10:00:00').toISOString()},end:{dateTime:new Date('2026-10-07T11:00:00').toISOString()}},
  ];
  const day6Only=authoredEvents({routines:[prep],meetings,days:['2026-10-06']});
  assert.deepEqual(day6Only.map(e=>e.id),[]);
  const bothDays=authoredEvents({routines:[prep],meetings,days:['2026-10-05','2026-10-06']});
  assert.deepEqual(bothDays.map(e=>e.id).sort(),['prep:cal:late:2026-10-06','prep:cal:span:2026-10-05','prep:cal:span:2026-10-06']);
  assert.equal(bothDays.find(e=>e.id==='prep:cal:late:2026-10-06').start.dateTime,new Date('2026-10-05T23:45:00').toISOString());
  const nonContiguous=authoredEvents({routines:[prep],meetings,days:['2026-10-05','2026-10-08']});
  assert.deepEqual(nonContiguous.map(e=>e.id),['prep:cal:span:2026-10-05']);
});

test('authoredEvents parity: historical alarms/extras filtering and overrides moving into or out of visible days',()=>{
  const routine={id:'r1',fields:{name:'Walk',enabled:true,triggerKind:'manual',hour:8,minute:0}};
  const alarms=[
    {id:'old-plain',fields:{label:'Old',fire:+new Date('2026-09-01T08:00:00')}},
    {id:'old-moved-in',fields:{label:'Moved in',fire:+new Date('2026-09-02T08:00:00')}},
    {id:'in-moved-out',fields:{label:'Moved out',fire:+new Date('2026-10-05T09:00:00')}},
    {id:'gap-alarm',fields:{label:'Gap',fire:+new Date('2026-10-06T09:00:00')}},
    {id:'visible-alarm',fields:{label:'Visible',fire:+new Date('2026-10-08T09:00:00')}},
  ];
  const extras=[
    {id:'ex-old',fields:{seriesID:'r1',start:+new Date('2026-09-01T10:00:00')}},
    {id:'ex-moved-in',fields:{seriesID:'r1',start:+new Date('2026-09-02T10:00:00')}},
    {id:'ex-moved-out',fields:{seriesID:'r1',start:+new Date('2026-10-05T11:00:00')}},
    {id:'ex-gap',fields:{seriesID:'r1',start:+new Date('2026-10-06T11:00:00')}},
  ];
  const overrides=[
    {id:'old-moved-in|main|2026-09-02',fields:{v:{reschedule:{_0:+new Date('2026-10-05T14:00:00')}}}},
    {id:'in-moved-out|main|2026-10-05',fields:{v:{reschedule:{_0:+new Date('2026-10-06T14:00:00')}}}},
    {id:'r1|extra:ex-moved-in|2026-09-02',fields:{v:{reschedule:{_0:+new Date('2026-10-08T15:00:00')}}}},
    {id:'r1|extra:ex-moved-out|2026-10-05',fields:{v:{reschedule:{_0:+new Date('2026-10-07T15:00:00')}}}},
  ];
  const rows=authoredEvents({routines:[routine],alarms,extras,overrides,days:['2026-10-05','2026-10-08']});
  assert.deepEqual(rows.map(e=>e.id).sort(),['extra:ex-moved-in','old-moved-in:main:2026-09-02','visible-alarm:main:2026-10-08']);
  assert.equal(rows.find(e=>e.id==='old-moved-in:main:2026-09-02').start.dateTime,new Date('2026-10-05T14:00:00').toISOString());
  assert.equal(rows.find(e=>e.id==='extra:ex-moved-in').start.dateTime,new Date('2026-10-08T15:00:00').toISOString());
});

test('plans and overview wire deduplicated matches filtering and indexed Set/Map lookups',()=>{
  const appSource=readFileSync(new URL('../public/app/assets/app.js',import.meta.url),'utf8');
  assert.match(appSource,/function completedOverrideKeys\(overrides\)/);
  assert.match(appSource,/overrides instanceof Set\?overrides\.has\(key\):/);
  assert.match(appSource,/if\(liveFilter\.terms\.some\(t=>t\.field!=='text'\)\)return calendarHTML;/);
  assert.match(appSource,/const routineByID=new Map\(\);/);
  assert.match(appSource,/routineByID\.get\(f\.seriesID\)/);
  assert.doesNotMatch(appSource,/const filtered=\(rows\)=>rows\.filter\(matches\)/);
});


test('shared calendars retain another person’s private Busy mirrors; ownership markers are not viewer ownership',()=>{
  for(const role of ['reader','writer','freeBusyReader']) for(const marker of [null,'banana','banana-beta','quarters']) {
    const e=event('private-block',{summary:'Busy',location:'Private address',description:'Private notes',hangoutLink:'https://meet.google.com/private',
      organizer:{email:'work@example.com'},attachments:[{title:'Private',fileUrl:'https://example.com/private'}],
      ...(marker?{extendedProperties:{private:{bananaVariant:marker,bananaItemID:'travel-owner-one'}}}:{})});
    const rows=calendarAgenda([fetched(e,cal('person-one@gmail.com',{accessRole:role}))],null,{details:true});
    assert.equal(rows.length,1,`${role} ${marker}`);assert.equal(rows[0].title,'Busy');assert.equal(rows[0].showsAsFree,false);
    assert.equal(rows[0].calendarID,'person-one@gmail.com');assert.equal(rows[0].location,'');assert.equal(rows[0].description,'');assert.equal(rows[0].joinURL,'');
    assert.deepEqual(rows[0].attachments,[]);assert.equal(rows[0].organizer,null);
    assert.equal(build([{event:e,calendar:cal('person-one@gmail.com',{accessRole:'owner',primary:true,dataOwner:undefined}),email:'person-one@gmail.com'}]).length,marker?0:1,marker?'the owner’s mirror remains hidden':'an unmarked standalone Busy blocker stays visible');
  }
});
test('shared privacy availability stays separate from unrelated simultaneous meetings and other people’s availability',()=>{
  const rows=build([fetched(event('mine',{summary:'Dentist'})),
    fetched(event('hers',{summary:'Busy'}),cal('wife',{accessRole:'reader'})),
    fetched(event('theirs',{summary:''}),cal('coach',{accessRole:'freeBusyReader'}))]);
  assert.equal(rows.length,3);assert.deepEqual(rows.filter(r=>r.title==='Busy').map(r=>r.calendarID).sort(),['coach','wife']);
});


test('shared manager access is not ownership; the data owner still keeps a clean calendar',()=>{
  const calendar=cal('secondary@group.calendar.google.com',{accessRole:'owner',dataOwner:'person-one@gmail.com'});
  const e=event('mirror',{summary:'Busy',extendedProperties:{private:{bananaVariant:'banana',bananaItemID:'work'}}});
  assert.equal(build([{event:e,calendar,email:'person-two@gmail.com'}]).length,1);
  assert.equal(build([{event:e,calendar,email:'PERSON-ONE@gmail.com'}]).length,0);
});

const ownerCal=(id,owner='owner@example.com')=>cal(id,{accessRole:'writer',dataOwner:owner});
const dinner=()=>event('dinner',{summary:'Dinner',iCalUID:'dinner-uid'});
const mirror=(id='mirror',overrides={})=>event(id,{summary:'Busy',extendedProperties:{private:{bananaVariant:'banana',bananaItemID:mirrorID('Dinner',Date.parse(event().start.dateTime),Date.parse(event().end.dateTime))}},...overrides});
test('shared mirrors join a visible source through losing invite provenance and keep all calendar indicators',()=>{
  const rows=build([fetched({...dinner(),id:'invite',location:'Restaurant'},cal('me')),fetched(dinner(),ownerCal('personal')),fetched(mirror(),ownerCal('fitness')),fetched(mirror('b'),ownerCal('work'))]);
  assert.equal(rows.length,1);assert.equal(rows[0].title,'Dinner');assert.equal(rows[0].location,'Restaurant');
  assert.deepEqual(rows[0].alsoOn.map(c=>c.calendarID).sort(),['fitness','personal','work']);
  assert.equal(Object.keys(rows[0]).some(k=>k.startsWith('_')),false);
});
test('without a visible source, proven mirrors form one private Busy that restores on hiding the source',()=>{
  const input=[fetched(dinner(),ownerCal('personal')),fetched(mirror(),ownerCal('fitness')),fetched(mirror('b'),ownerCal('work'))];
  assert.equal(build(input)[0].title,'Dinner');const rows=build(input.slice(1));
  assert.equal(rows.length,1);assert.equal(rows[0].title,'Busy');assert.equal(rows[0].location,'');assert.equal(rows[0].alsoOn.length,1);
});
test('a mirror folds into its one visible source whoever owns either calendar; absent metadata and non-mirror markers never consume Busy',()=>{
  for(const c of [ownerCal('fitness','another@example.com'),cal('fitness',{accessRole:'reader'})]){
    const rows=build([fetched(dinner(),ownerCal('personal')),fetched(mirror(),c)]);
    assert.equal(rows.length,1);assert.equal(rows[0].title,'Dinner');assert.deepEqual(rows[0].alsoOn.map(c=>c.calendarID),['fitness']);
  }
  for(const e of [event('busy',{summary:'Busy'}),mirror('b',{extendedProperties:{private:{bananaVariant:'banana',bananaItemID:'travel-other'}}})])assert.equal(build([fetched(dinner(),ownerCal('personal')),fetched(e,ownerCal('fitness'))]).length,2);
});
test('an event on a shared calendar and another person’s Busy copy of it are one entry for the viewer',()=>{
  const family=cal('household@group.calendar.google.com',{summary:'Household',accessRole:'owner',dataOwner:undefined});
  const walk=event('walk',{summary:'Walk in the park'});
  const copy=event('copy',{summary:'Busy',extendedProperties:{private:{bananaVariant:'banana',bananaItemID:mirrorID('Walk in the park',Date.parse(walk.start.dateTime),Date.parse(walk.end.dateTime))}}});
  const partnerPersonal=cal('partner-personal@group.calendar.google.com',{summary:'Personal',accessRole:'reader',dataOwner:'partner@plan.example'});
  const rows=calendarAgenda([{event:walk,calendar:family,email:'noor@plan.example'},{event:copy,calendar:partnerPersonal,email:'noor@plan.example'}],null);
  assert.equal(rows.length,1);assert.equal(rows[0].title,'Walk in the park');
  assert.deepEqual(rows[0].alsoOn.map(c=>c.calendarID),['partner-personal@group.calendar.google.com']);
  const redacted=calendarAgenda([{event:walk,calendar:family,email:'noor@plan.example'},{event:event('copy',{summary:'Busy'}),calendar:partnerPersonal,email:'noor@plan.example'}],null);
  assert.equal(redacted.length,2,'without the marker nothing proves the Busy is a copy');
});
test('ambiguous sources, stale fingerprints, extended coverage and free originals stay separate',()=>{
  const original=fetched(dinner(),ownerCal('personal')),busy=fetched(mirror(),ownerCal('fitness'));
  assert.equal(build([original,busy,fetched({...dinner(),id:'different',iCalUID:'another-uid'},ownerCal('work'))]).length,3);
  assert.equal(build([fetched({...dinner(),summary:'Supper'},ownerCal('personal')),busy]).length,2);
  assert.equal(build([original,fetched(mirror('long',{end:{dateTime:'2026-10-05T17:00:00Z'}}),ownerCal('fitness'))]).length,2);
  assert.equal(build([fetched({...dinner(),transparency:'transparent'},ownerCal('personal')),busy]).length,2);
});
test('redacted attendee copies with the same instance UID use independently visible details',()=>{
  const rows=build([fetched(dinner(),cal('me')),fetched(event('redacted',{summary:'Busy',iCalUID:'dinner-uid'}),ownerCal('personal'))]);
  assert.equal(rows.length,1);assert.equal(rows[0].title,'Dinner');assert.equal(rows[0].alsoOn.length,1);
});
test('legacy native Dinner mirror fingerprint matches exactly',()=>{
  assert.equal(mirrorID('Dinner',Date.parse('2026-10-23T22:00:00Z'),Date.parse('2026-10-24T01:00:00Z')),'mirror-acf52a72cdfbcbc5');
});

test('flight route reconciliation still handles independently created Google and airline UIDs',()=>{
  const rows=build([fetched(event('airline',{summary:'UA 123 EWR → MIA',iCalUID:'airline'})),fetched(event('google',{summary:'United flight to Miami',iCalUID:'google'}),cal('work'))]);
  assert.equal(rows.length,1);
});

test('moved recurring occurrences keep originalStartTime identity even at identical displayed times',()=>{
  const instance=(id,originalStart)=>({...dinner(),id,iCalUID:'series-uid',recurringEventId:'series',originalStartTime:{dateTime:originalStart}});
  const a=fetched(instance('a','2026-10-04T15:00:00Z'),ownerCal('personal'));
  assert.equal(build([a,fetched(instance('b','2026-10-05T15:00:00Z'),ownerCal('work')),fetched(mirror(),ownerCal('fitness'))]).length,3);
  assert.equal(build([a,fetched(instance('copy','2026-10-04T11:00:00-04:00'),ownerCal('work'))]).length,1);
});

test('two people: copies of a blocking calendar’s event are hidden wherever the viewer can see the source, and the source names where it blocks',()=>{
  const household=cal('household@group.calendar.google.com',{summary:'Household',accessRole:'owner',dataOwner:undefined});
  const walk=event('walk',{summary:'Walk in the park'});
  const traced=(id,extra={})=>event(id,{summary:'Busy',extendedProperties:{private:{bananaVariant:'banana',bananaItemID:'mirror-0'},shared:{bananaSource:sourceKey(household.id,'walk')}},...extra});
  const personal=cal('partner-personal@group.calendar.google.com',{summary:'Personal',accessRole:'reader',dataOwner:'partner@plan.example'});
  const primary=cal('partner@plan.example',{summary:'partner@plan.example',accessRole:'reader'});
  const noor=email=>({email:'noor@plan.example'});
  const rows=calendarAgenda([{event:walk,calendar:household,...noor()},{event:traced('copy-1'),calendar:personal,...noor()},{event:traced('copy-2'),calendar:primary,...noor()}],null);
  assert.equal(rows.length,1);assert.equal(rows[0].title,'Walk in the park');
  assert.deepEqual(rows[0].blocksOn.map(c=>c.calendar).sort(),['Personal','partner@plan.example']);
  const freeBusy=cal('partner-work@group.calendar.google.com',{accessRole:'freeBusyReader'});
  const opaque=event('opaque',{summary:undefined});
  assert.equal(calendarAgenda([{event:walk,calendar:household,...noor()},{event:opaque,calendar:freeBusy,...noor()}],null).length,2);
  assert.equal(calendarAgenda([{event:traced('copy-1'),calendar:personal,...noor()}],null).length,1);
});
test('source keys match the native writer’s',()=>{
  assert.equal(sourceKey('household@group.calendar.google.com','walk'),'src-c7561de64aec65e9');
});

test('Reclaim sync copies fold into connected sources and stay hidden for unconnected placeholders without affecting real events or shared availability',()=>{
  const copyProps=(calID='personal',evID='dentist-1')=>({
    reclaim_entry_source:'RECLAIM_SYNC',
    'reclaim.personalSync':'true',
    'reclaim.personalSync.calendarId':calID,
    'reclaim.personalSync.eventId':evID,
    'reclaim.personalSync.reclaimCalendarId':'2773209',
  });
  const dentist=event('dentist-1',{summary:'Dentist'});
  for(const [summary,end] of [['Busy','2026-10-05T16:00:00Z'],['Personal Commitment','2026-10-05T16:05:00Z']]){
    const copy=event(`reclaim-${summary}`,{summary,end:{dateTime:end},extendedProperties:{private:copyProps()}});
    const rows=build([fetched(dentist,cal('personal')),fetched(copy,cal('work'))]);
    assert.deepEqual(rows.map(r=>r.title),['Dentist']);
    assert.deepEqual(rows[0].blocksOn.map(b=>b.calendarID),['work']);
  }
  const timedHidden=event('reclaim-timed',{summary:'Busy',extendedProperties:{private:copyProps('unconnected','src-1')}});
  const allDayHidden=event('reclaim-allday',{summary:'Busy',start:{date:'2026-10-05'},end:{date:'2026-10-06'},extendedProperties:{private:copyProps('unconnected','src-2')}});
  const titledVisible=event('reclaim-titled',{summary:'Client Review',extendedProperties:{private:copyProps('unconnected','src-3')}});
  assert.deepEqual(build([fetched(timedHidden,cal('work')),fetched(allDayHidden,cal('work')),fetched(titledVisible,cal('work'))]).map(r=>r.title),['Client Review']);

  const connectedLunch=event('lunch',{summary:'Lunch',extendedProperties:{private:{reclaim_entry_source:'CONNECTED_CALENDAR','reclaim.ce.lineageId':'lin-1'}}});
  const connectedBusy=event('conn-busy',{summary:'Busy',start:{dateTime:'2026-10-05T17:00:00Z'},end:{dateTime:'2026-10-05T18:00:00Z'},extendedProperties:{private:{reclaim_entry_source:'CONNECTED_CALENDAR','reclaim.personalSync':'false'}}});
  assert.deepEqual(build([fetched(connectedLunch),fetched(connectedBusy)]).map(r=>r.title),['Lunch','Busy']);

  const sharedReclaim=event('shared-r',{summary:'Busy',extendedProperties:{private:copyProps('unconnected','src-4')}});
  const sharedRows=calendarAgenda([fetched(sharedReclaim,cal('partner@plan.example',{accessRole:'reader',dataOwner:'partner@plan.example'}))],null);
  assert.deepEqual(sharedRows.map(r=>r.title),['Busy']);
  const webShareRows=calendarAgenda([fetched(sharedReclaim,cal('partner@plan.example',{accessRole:'reader',dataOwner:'partner@plan.example'}))],null,{includeBusy:true,allDay:true,ownedCalendarIDs:new Set(),details:true});
  assert.deepEqual(webShareRows.map(r=>r.title),['Busy']);
});

test('calendar accessibility: timed event labels expose completed, skipped, free, and location states cleanly',()=>{
  const fmt=v=>v.slice(11,16);
  const base={title:'Design review',start:{dateTime:'2026-10-05T15:00:00Z'},end:{dateTime:'2026-10-05T16:00:00Z'},calendar:'Work'};
  assert.equal(calendarEventLabel(base,fmt),'Design review, 15:00 to 16:00, Work');
  assert.deepEqual(calendarEventStates(base),[]);
  assert.equal(calendarEventLabel({...base,completed:true},fmt),'Design review, 15:00 to 16:00, Work, Completed');
  assert.equal(calendarEventLabel({...base,skipped:true},fmt),'Design review, 15:00 to 16:00, Work, Skipped');
  assert.equal(calendarEventLabel({...base,showsAsFree:true},fmt),'Design review, 15:00 to 16:00, Work, Free');
  assert.equal(calendarEventLabel({...base,location:'HQ 4th floor'},fmt),'Design review, 15:00 to 16:00, Work, HQ 4th floor');
  assert.equal(calendarEventLabel({...base,location:'   '},fmt),'Design review, 15:00 to 16:00, Work');
  assert.equal(
    calendarEventLabel({...base,alsoOn:[{calendar:'Personal'}],completed:true,skipped:true,showsAsFree:true,location:'Room 2'},fmt),
    'Design review, 15:00 to 16:00, Work, also on Personal, Completed, Skipped, Free, Room 2'
  );
  assert.deepEqual(calendarEventStates({completed:true,skipped:true,showsAsFree:true}),['Completed','Skipped','Free']);
  assert.equal(allDayEventText({title:'Conference',showsAsFree:false}),'Conference');
  assert.equal(allDayEventText({title:'Out of office',showsAsFree:true}),'Out of office · Free');
});

test('calendar accessibility: short events enforce 24px minimum height in layout and stylesheet, and app.js wires state helpers',()=>{
  for(const minutes of [0,10,15,23,24])assert.equal(calendarEventHeight(540,540+minutes),24,`${minutes}m`);
  assert.ok(calendarEventHeight(540,570)>24);
  assert.equal(calendarEventHeight(540,600),58);
  const css=readFileSync(new URL('../public/app/assets/app.css',import.meta.url),'utf8');
  assert.match(css,/\.calendar-event\{[^}]*min-height:24px/);
  assert.doesNotMatch(css,/\.calendar-event\{[^}]*min-height:23px/);
  const appSource=readFileSync(new URL('../public/app/assets/app.js',import.meta.url),'utf8');
  assert.match(appSource,/calendarEventHeight\(start,end\)/);
  assert.match(appSource,/aria-label="\$\{escape\(calendarEventLabel\(e,time\)\)\}"/);
  assert.match(appSource,/allDayEventText\(e\)/);
  assert.match(appSource,/calendarEventStates\(e\)/);
});
