export const localDay=(date)=>{const d=new Date(date);return `${d.getFullYear()}-${String(d.getMonth()+1).padStart(2,'0')}-${String(d.getDate()).padStart(2,'0')}`;};
export function stepDay(key,by){const d=new Date(key+'T12:00:00');d.setDate(d.getDate()+by);return localDay(d);}
export function visibleDays(selected,mode,firstWeekday=2){
  const start=mode==='week'?stepDay(selected,-((new Date(selected+'T12:00:00').getDay()-(firstWeekday-1)+7)%7)):selected;
  return Array.from({length:mode==='week'?7:1},(_,i)=>stepDay(start,i));
}
export function eventOnDay(e,key){
  if(e.start?.date)return e.start.date<=key&&(e.end?.date??stepDay(e.start.date,1))>key;
  const from=new Date(key+'T00:00:00'),to=new Date(stepDay(key,1)+'T00:00:00');
  return +new Date(e.start?.dateTime)<+to&&+new Date(e.end?.dateTime)>+from;
}
export function eventMinutes(e,key){
  const start=new Date(e.start.dateTime),end=new Date(e.end.dateTime),from=new Date(key+'T00:00:00'),to=new Date(stepDay(key,1)+'T00:00:00');
  return {start:start<from?0:start.getHours()*60+start.getMinutes(),end:end>=to?1440:end.getHours()*60+end.getMinutes()};
}
export const calendarEventHeight=(start,end)=>Math.max(24,(end-start)/60*58);
export function calendarEventStates(e){
  const states=[];
  if(e.completed)states.push('Completed');
  if(e.skipped)states.push('Skipped');
  if(e.showsAsFree)states.push('Free');
  return states;
}
export function calendarEventLabel(e,formatTime){
  const location=typeof e.location==='string'?e.location.trim():'';
  return [
    e.title,
    `${formatTime(e.start.dateTime)} to ${formatTime(e.end.dateTime)}`,
    e.calendar,
    e.alsoOn?.length?`also on ${e.alsoOn.map(c=>c.calendar).join(', ')}`:'',
    ...calendarEventStates(e),
    location,
  ].filter(Boolean).join(', ');
}
export const allDayEventText=(e)=>`${e.title}${e.showsAsFree?' · Free':''}`;
export function layoutEvents(events,key){
  const ordered=events.map(event=>({event,...eventMinutes(event,key)})).sort((a,b)=>a.start-b.start||a.end-b.end||String(a.event.id).localeCompare(String(b.event.id)));
  const groups=[];let group=[],until=-1;
  for(const item of ordered){if(group.length&&until-item.start<1){groups.push(group);group=[];until=-1;}group.push(item);until=Math.max(until,item.end);}
  if(group.length)groups.push(group);
  return groups.flatMap(group=>{const lanes=[];for(const item of group){let lane=lanes.findIndex(end=>end-item.start<1);if(lane<0)lane=lanes.length;lanes[lane]=item.end;item.lane=lane;}return group.map(item=>({...item,lanes:lanes.length}));});
}
export function authoredEvents({routines=[],alarms=[],extras=[],overrides=[],wakePlan=null,meetings=[],days=[]}){
  if(!days.length)return [];
  const plain=r=>r.fields.v??r.fields,byID=new Map(routines.map(r=>[r.id,{...plain(r),id:r.id}]));
  const exceptions=new Map(),overriddenMainIDs=new Set(),overriddenExtraSlots=new Set();
  for(const o of overrides){
    exceptions.set(o.id,plain(o));
    const firstSep=o.id.indexOf('|'),lastSep=o.id.lastIndexOf('|');
    if(firstSep>0&&lastSep>firstSep){
      const slot=o.id.slice(firstSep+1,lastSep);
      if(slot==='main')overriddenMainIDs.add(o.id.slice(0,firstSep));
      else if(slot.startsWith('extra:'))overriddenExtraSlots.add(slot);
    }
  }
  const dayBounds=[];
  let minFrom=Infinity,maxTo=-Infinity,isContiguous=true;
  for(let i=0;i<days.length;i++){
    const day=days[i],base=new Date(day+'T00:00:00'),fromMs=+base,toMs=+new Date(stepDay(day,1)+'T00:00:00');
    if(fromMs<minFrom)minFrom=fromMs;
    if(toMs>maxTo)maxTo=toMs;
    if(i>0&&fromMs!==dayBounds[i-1].toMs)isContiguous=false;
    dayBounds.push({day,base,fromMs,toMs,weekday:base.getDay()+1});
  }
  const overlapsVisibleDays=(startMs)=>{
    const endMs=startMs+600000;
    if(startMs>=maxTo||endMs<=minFrom)return false;
    if(isContiguous)return true;
    return dayBounds.some(d=>startMs<d.toMs&&endMs>d.fromMs);
  };
  const wakeByDay=new Map();
  for(const d of wakePlan?.plan?.days??[]){
    const key=localDay(d.date);
    if(!wakeByDay.has(key))wakeByDay.set(key,d);
  }
  const enabledRoutines=[],matchKeywords=new Map();
  let firstWake=null,secondWake=null,hasCalendarMatch=false;
  for(const r of byID.values()){
    if(r.enabled===false)continue;
    enabledRoutines.push(r);
    if(r.cueType==='wake'){
      if(!firstWake)firstWake=r;
      else if(!secondWake)secondWake=r;
    }
    if(r.triggerKind==='calendarMatch'&&r.matchKeywords?.length){
      hasCalendarMatch=true;
      matchKeywords.set(r.id,r.matchKeywords.map(k=>k.toLowerCase()));
    }
  }
  const meetingsByDay=hasCalendarMatch?dayBounds.map(()=>[]):null;
  if(hasCalendarMatch){
    for(const event of meetings){
      if(event.allDay)continue;
      const startMs=+new Date(event.start?.dateTime),endMs=+new Date(event.end?.dateTime);
      if(!Number.isFinite(startMs)||!Number.isFinite(endMs)||startMs>=maxTo||endMs<=minFrom)continue;
      const item={id:event.id,startMs,lowerTitle:(event.title??'').toLowerCase()};
      for(let i=0;i<dayBounds.length;i++){
        if(startMs<dayBounds[i].toMs&&endMs>dayBounds[i].fromMs)meetingsByDay[i].push(item);
      }
    }
  }
  const out=[];
  function add(r,start,day,slot='main',label='Routine',id){
    const startMs=typeof start==='number'?start:+start;
    if(!Number.isFinite(startMs))return;
    const exception=exceptions.get(`${r.id}|${slot}|${day}`);
    const movedMs=exception?.completed?.scheduledStart
      ?(typeof exception.completed.scheduledStart==='number'?exception.completed.scheduledStart:+new Date(exception.completed.scheduledStart))
      :exception?.reschedule
        ?(typeof exception.reschedule._0==='number'?exception.reschedule._0:+new Date(exception.reschedule._0))
        :startMs;
    if(!Number.isFinite(movedMs)||!overlapsVisibleDays(movedMs))return;
    out.push({id:id??`${r.id}:${slot}:${day}`,title:r.name||r.label||'Routine',start:{dateTime:new Date(movedMs).toISOString()},end:{dateTime:new Date(movedMs+600000).toISOString()},
      calendar:label,email:'',alsoOn:[],allDay:false,cue:true,completed:Boolean(exception?.completed),completedAt:exception?.completed?.at,skipped:Boolean(exception?.skip),record:{type:label==='Alarm'?'plan.alarm':'plan.routine',id:r.id,fields:r}});
  }
  for(let i=0;i<dayBounds.length;i++){
    const {day,base,weekday}=dayBounds[i];
    const at=(h,m)=>{const t=new Date(base);t.setHours(h??0,m??0,0,0);return +t;};
    const wakeDay=wakeByDay.get(day),plannedMs=wakeDay?.wake!=null?(typeof wakeDay.wake==='number'?wakeDay.wake:+new Date(wakeDay.wake)):null;
    const dayMeetings=meetingsByDay?meetingsByDay[i]:null;
    for(const r of enabledRoutines){
      switch(r.triggerKind){
        case 'time':
          for(const slot of [{id:'main',hour:r.hour,minute:r.minute,weekdays:r.weekdays},...(r.extraSlots??[])])if(!slot.weekdays?.length||slot.weekdays.includes(weekday))add(r,at(slot.hour,slot.minute),day,slot.id);
          break;
        case 'earliestMeeting':add(r,plannedMs??at(r.hour,r.minute),day);break;
        case 'wakeUp':{
          if(r.weekdays?.length&&!r.weekdays.includes(weekday))break;
          const wake=firstWake&&firstWake.id!==r.id?firstWake:secondWake;
          const startMs=plannedMs??(wake?at(wake.hour,wake.minute):null);
          add(r,startMs!=null?startMs+Math.max(0,r.leadMinutes??0)*60000:at(r.hour,r.minute),day);break;
        }
        case 'workoutStart': {
          const override=exceptions.get(`${r.id}|main|${day}`);
          const booked=override?.completed?.scheduledStart??override?.reschedule?._0;
          if(booked!=null)add(r,at(r.hour,r.minute),day);
          break;
        }
        case 'calendarMatch':{
          const keywords=matchKeywords.get(r.id);
          if(!keywords)break;
          const leadMs=(r.leadMinutes??0)*60000;
          for(const event of dayMeetings)if(keywords.some(k=>event.lowerTitle.includes(k)))add(r,event.startMs-leadMs,day,`cal:${event.id}`);
          break;
        }
      }
    }
  }
  for(const r of alarms){
    const f=plain(r);
    if(f.fire==null)continue;
    const fireMs=typeof f.fire==='number'?f.fire:+new Date(f.fire);
    if(!Number.isFinite(fireMs))continue;
    if(!overriddenMainIDs.has(r.id)&&!overlapsVisibleDays(fireMs))continue;
    add({...f,id:r.id},fireMs,localDay(fireMs),'main','Alarm');
  }
  for(const extra of extras){
    const f=plain(extra),r=byID.get(f.seriesID);
    if(!r)continue;
    const startMs=typeof f.start==='number'?f.start:+new Date(f.start);
    if(!Number.isFinite(startMs))continue;
    const slot=`extra:${extra.id}`;
    if(!overriddenExtraSlots.has(slot)&&!overlapsVisibleDays(startMs))continue;
    add(r,startMs,localDay(startMs),slot,'Routine',slot);
  }
  return out;
}
