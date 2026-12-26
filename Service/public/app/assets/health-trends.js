import {localDay,stepDay} from './plan-model.js';
import {swiftMillis} from './workout-model.js';

const cumulative=new Set(['steps','activeEnergyKcal','basalEnergyKcal','exerciseMinutes','flightsClimbed']);
const EMPTY_POINTS=[];
const snapshotIndex=new WeakMap();
const windowMidnights=new WeakMap();
const spansCache=new Map();
const SPANS_CACHE_LIMIT=16;
const midnight=key=>new Date(Number(key.slice(0,4)),Number(key.slice(5,7))-1,Number(key.slice(8,10))).getTime();
const utcDayMillis=key=>Date.UTC(Number(key.slice(0,4)),Number(key.slice(5,7))-1,Number(key.slice(8,10)));
const dayDistance=(a,b)=>(utcDayMillis(b)-utcDayMillis(a))/86400000;
function span(start,end){
  const count=dayDistance(start,end);
  const days=new Array(count);
  const midnights=new Float64Array(count+1);
  const cursor=new Date(Number(start.slice(0,4)),Number(start.slice(5,7))-1,Number(start.slice(8,10)),12,0,0);
  for(let i=0;i<count;i++){
    const y=cursor.getFullYear(),m=cursor.getMonth(),d=cursor.getDate();
    days[i]=`${y}-${String(m+1).padStart(2,'0')}-${String(d).padStart(2,'0')}`;
    midnights[i]=new Date(y,m,d).getTime();
    cursor.setDate(d+1);
  }
  midnights[count]=midnight(end);
  const result={start:midnights[0],end:midnights[count],startDay:start,endDay:end,days};
  windowMidnights.set(result,midnights);
  return result;
}
export function trendSpans(through,count,today=localDay(Date.now())){
  count=[7,30,90,365].includes(Number(count))?Number(count):90;
  if(!/^\d{4}-\d{2}-\d{2}$/.test(through)||through>=today)through=stepDay(today,-1);
  const cacheKey=`${through}|${count}|${today}`;
  const cached=spansCache.get(cacheKey);
  if(cached)return cached;
  const end=stepDay(through,1),start=stepDay(end,-count);
  const result={current:span(start,end),previous:span(stepDay(start,-count),start)};
  if(spansCache.size>=SPANS_CACHE_LIMIT)spansCache.delete(spansCache.keys().next().value);
  spansCache.set(cacheKey,result);
  return result;
}
function normalizePoints(raw){
  const points=[];
  for(let i=0;i<raw.length;i++){
    const p=raw[i],rawDate=p.date;
    if(!Number.isFinite(rawDate)||!Number.isFinite(p.value))continue;
    const date=swiftMillis(rawDate);
    points.push({date,day:localDay(date),value:p.value});
  }
  points.sort((a,b)=>a.date-b.date);
  return points;
}
function indexedPoints(data,key){
  const raw=data?.trends?.[key];
  if(!Array.isArray(raw)||!raw.length)return EMPTY_POINTS;
  if(data&&typeof data==='object'){
    let byKey=snapshotIndex.get(data);
    if(!byKey){byKey=new Map();snapshotIndex.set(data,byKey);}
    const cached=byKey.get(key);
    if(cached&&cached.raw===raw)return cached.points;
    const points=normalizePoints(raw);
    byKey.set(key,{raw,points});
    return points;
  }
  return normalizePoints(raw);
}
function lowerBoundDay(points,day,low=0){
  let high=points.length;
  while(low<high){
    const mid=(low+high)>>>1;
    if(points[mid].day<day)low=mid+1;
    else high=mid;
  }
  return low;
}
function sliceScaled(points,begin,end,factor){
  if(begin>=end)return [];
  if(factor===1)return points.slice(begin,end);
  const out=new Array(end-begin);
  for(let i=begin;i<end;i++){
    const p=points[i];
    out[i-begin]={date:p.date,day:p.day,value:p.value*factor};
  }
  return out;
}
function summarizeSlice(isCumulative,points,startDay,endDay,length,firstDay){
  let sum=0,recorded=0,lastDay='';
  const count=points.length;
  for(let i=0;i<count;i++){
    const p=points[i];
    sum+=p.value;
    if(p.day!==lastDay){recorded++;lastDay=p.day;}
  }
  if(isCumulative){
    let denominator=0;
    if(firstDay){
      if(firstDay<=startDay)denominator=length;
      else if(firstDay<endDay)denominator=dayDistance(firstDay,endDay);
    }
    return {value:denominator>0?sum/denominator:null,recorded,denominator,kind:'Daily average'};
  }
  return {value:count?sum/count:null,recorded,denominator:count,kind:'Average'};
}
export function trendBuckets(key,points,window,group,firstDay){
  const out=[],isCumulative=cumulative.has(key);
  const midnights=windowMidnights.get(window);
  const days=midnights?window.days:null;
  const totalDays=days?days.length:0;
  let index=lowerBoundDay(points,window.startDay);
  let offset=0;
  let bucketStart=midnights?midnights[0]:midnight(window.startDay);
  for(let from=window.startDay;from<window.endDay;){
    let to,length,bucketEnd;
    if(group==='month'){
      const d=new Date(Number(from.slice(0,4)),Number(from.slice(5,7))-1,1,12,0,0);
      d.setMonth(d.getMonth()+1);
      to=localDay(d);
      if(to>window.endDay)to=window.endDay;
      length=dayDistance(from,to);
      bucketEnd=midnights?midnights[offset+length]:midnight(to);
    }else if(days){
      const step=group==='week'?7:1;
      const nextOffset=offset+step<totalDays?offset+step:totalDays;
      to=nextOffset<totalDays?days[nextOffset]:window.endDay;
      length=nextOffset-offset;
      bucketEnd=midnights[nextOffset];
    }else{
      to=stepDay(from,group==='week'?7:1);
      if(to>window.endDay)to=window.endDay;
      length=dayDistance(from,to);
      bucketEnd=midnight(to);
    }
    let sum=0,count=0,recorded=0,lastDay='';
    while(index<points.length&&points[index].day<to){
      const p=points[index++];
      sum+=p.value;
      count++;
      if(p.day!==lastDay){recorded++;lastDay=p.day;}
    }
    let bucketValue,denominator,kind;
    if(isCumulative){
      denominator=0;
      if(firstDay){
        if(firstDay<=from)denominator=length;
        else if(firstDay<to)denominator=dayDistance(firstDay,to);
      }
      bucketValue=denominator>0?sum/denominator:null;
      kind='Daily average';
    }else{
      bucketValue=count?sum/count:null;
      denominator=count;
      kind='Average';
    }
    out.push({value:bucketValue,recorded,denominator,kind,start:bucketStart,end:bucketEnd,startDay:from,endDay:to,offset,length});
    offset+=length;
    bucketStart=bucketEnd;
    from=to;
  }
  return out;
}
export function matchBucketPoints(buckets,points){
  const rows=[];
  let index=0;
  for(let i=0;i<buckets.length;i++){
    const bucket=buckets[i];
    if(bucket.value==null)continue;
    while(index<points.length&&points[index].date<bucket.start)index++;
    const begin=index;
    while(index<points.length&&points[index].date<bucket.end)index++;
    rows.push({bucket,points:points.slice(begin,index)});
  }
  return rows;
}
export function healthTrend(data,key,{through,days=90,group='day',factor=1,today=localDay(Date.now()),windows}={}){
  const allPoints=indexedPoints(data,key);
  const first=allPoints[0]?.day;
  const resolvedWindows=windows??trendSpans(through,days,today);
  const prevWin=resolvedWindows.previous,curWin=resolvedWindows.current;
  const prevStart=lowerBoundDay(allPoints,prevWin.startDay);
  const prevEnd=lowerBoundDay(allPoints,prevWin.endDay,prevStart);
  const curStart=curWin.startDay===prevWin.endDay?prevEnd:lowerBoundDay(allPoints,curWin.startDay);
  const curEnd=lowerBoundDay(allPoints,curWin.endDay,curStart);
  const previousPoints=sliceScaled(allPoints,prevStart,prevEnd,factor);
  const currentPoints=sliceScaled(allPoints,curStart,curEnd,factor);
  const isCumulative=cumulative.has(key);
  const current=summarizeSlice(isCumulative,currentPoints,curWin.startDay,curWin.endDay,curWin.days.length,first);
  const previous=summarizeSlice(isCumulative,previousPoints,prevWin.startDay,prevWin.endDay,prevWin.days.length,first);
  return {key,group,windows:resolvedWindows,current,previous,isCumulative,
    change:current.value!=null&&previous.value!=null&&previous.value!==0?(current.value/previous.value-1)*100:null,
    currentBuckets:trendBuckets(key,currentPoints,curWin,group,first),
    previousBuckets:trendBuckets(key,previousPoints,prevWin,group,first),
    points:currentPoints,
    previousPoints};
}
const escape=v=>String(v??'').replace(/[&<>"']/g,c=>'&#'+c.charCodeAt(0)+';');
export function trendChartHTML(trend,label,unit){
  const all=[...trend.currentBuckets,...trend.previousBuckets].filter(p=>p.value!=null);
  if(!all.length)return '<p class="subtle">No readings in either period.</p>';
  const lo=Math.min(...all.map(p=>p.value)),hi=Math.max(...all.map(p=>p.value)),padding=(hi-lo)*.12||Math.max(1,Math.abs(hi)*.05);
  const bottom=trend.isCumulative?Math.min(0,lo):lo-padding,top=hi+padding,range=top-bottom||1;
  const count=trend.windows.current.days.length;
  const x=p=>30+(p.offset+(p.length-1)/2)/Math.max(1,count-1)*550;
  const y=p=>132-(p.value-bottom)/range*110;
  const trace=(rows,ghost)=>{
    let paths=[],path=[];const dots=[];
    const finish=()=>{if(path.length){paths.push(path.join(' '));if(rows.length>31&&path.length===1){const [cx,cy]=path[0].split(',');dots.push('<circle cx="'+cx+'" cy="'+cy+'" r="2"/>');}}path=[];};
    for(const p of rows){
      if(p.value==null){finish();continue;}
      path.push(x(p).toFixed(2)+','+y(p).toFixed(2));
      if(rows.length<=31)dots.push('<circle cx="'+x(p).toFixed(2)+'" cy="'+y(p).toFixed(2)+'" r="'+(rows.length>100?1:2)+'"/>');
    }
    finish();
    return '<g class="'+(ghost?'trend-previous':'trend-current')+'">'+paths.map(p=>'<polyline points="'+p+'"/>').join('')+dots.join('')+'</g>';
  };
  const n=v=>v.toLocaleString(undefined,{maximumFractionDigits:1});
  return '<svg class="trend-chart" viewBox="0 0 600 160" role="img" aria-label="'+escape(label+' in '+unit+'. Solid: selected period; dashed: preceding equivalent period. Shared vertical scale; aligned by elapsed days.')+'">'+
    '<text x="30" y="12">'+escape(n(top))+'</text><text x="30" y="151">'+escape(n(bottom))+'</text>'+
    trace(trend.previousBuckets,true)+trace(trend.currentBuckets,false)+'</svg>';
}
