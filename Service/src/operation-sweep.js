import {parseMailOperation,mailOperation} from './mail-operation.js';
import {parseCalendarOperation,calendarOperation} from './calendar-operation.js';
import {createVault} from './crypto.js';

export const SWEEP_AFTER=5*60*1000;
export const SWEEP_BATCH=25, SWEEP_PER_ACCOUNT=10;
export const SWEEP_SCAN=400;
export const NEVER_REPLAY_UNSENT=0;

export const HANDLERS=[
 {parse:parseMailOperation,run:mailOperation,maxUnsentAge:null},
 {parse:parseCalendarOperation,run:calendarOperation,maxUnsentAge:NEVER_REPLAY_UNSENT},
];

export async function settleOperation(deps,vault,account,operationID,status,message) {
 const body={error:{code:status,message},bananaOperation:{id:operationID,state:'done'}};
 await deps.db.run("UPDATE provider_operations SET state='done',response_status=?,response_cipher=?,lease=NULL,lease_until=NULL,updated_at=? WHERE account_id=? AND operation_id=? AND state<>'done'",
  status,await vault.seal('provider-operation:'+account,JSON.stringify(body)),deps.now(),account,operationID);
}

export const CANDIDATES_SQL=`SELECT account_id,operation_id,resource_key,created_at,(dispatch_cipher IS NOT NULL) AS dispatched
  FROM provider_operations
  WHERE (state='pending' AND dispatch_cipher IS NULL AND updated_at<?) OR (state='running' AND lease_until<?) OR (state='uncertain' AND updated_at<?)
  ORDER BY created_at,operation_id LIMIT ?`;
export const EARLIER_SQL="SELECT 1 AS x FROM provider_operations WHERE account_id=? AND resource_key=? AND state<>'done' AND (created_at<? OR (created_at=? AND operation_id<?)) LIMIT 1";
export const SUPERSEDED_SQL="SELECT 1 AS x FROM provider_operations WHERE account_id=? AND resource_key=? AND created_at>? AND state='done' AND response_status BETWEEN 200 AND 299 LIMIT 1";

export async function sweepStaleOperations(deps,vault,handlers=HANDLERS) {
 const t=deps.now(),quiet=t-SWEEP_AFTER,out={replayed:0,settled:0,skipped:0,failed:0};
 const candidates=await deps.db.all(CANDIDATES_SQL,quiet,quiet,quiet,SWEEP_SCAN);
 const taken=new Set(),perAccount=new Map();
 let picked=0;
 for(const row of interleave(candidates)) {
  if(picked>=SWEEP_BATCH)break;
  if((perAccount.get(row.account_id)??0)>=SWEEP_PER_ACCOUNT)continue;
  const item=row.account_id+'\n'+row.resource_key;
  if(taken.has(item))continue;
  const earlier=await deps.db.first(EARLIER_SQL,
   row.account_id,row.resource_key,row.created_at,row.created_at,row.operation_id);
  if(earlier)continue;
  const superseded=await deps.db.first(SUPERSEDED_SQL,
   row.account_id,row.resource_key,row.created_at);
  if(superseded)continue;
  taken.add(item);picked++;perAccount.set(row.account_id,(perAccount.get(row.account_id)??0)+1);
  try {
   const stored=await deps.db.first("SELECT request_cipher FROM provider_operations WHERE account_id=? AND operation_id=?",row.account_id,row.operation_id);
   const request=JSON.parse(await vault.open('provider-operation:'+row.account_id,stored.request_cipher));
   const handler=handlers.find(h=>h.parse(request));
   if(!handler){out.skipped++;continue;}
   if(handler.maxUnsentAge!=null&&!row.dispatched&&t-row.created_at>handler.maxUnsentAge) {
    await settleOperation(deps,vault,row.account_id,row.operation_id,412,'This changed since you made your edit. Open it again, then make yours.');
    out.settled++;continue;
   }
   const answer=await handler.run(deps,vault,row.account_id,request);
   if(answer?.status>=200&&answer.status<300)out.replayed++;else out.failed++;
  } catch { out.failed++; }
 }
 return out;
}

export function interleave(rows) {
 const queues=new Map();
 for(const row of rows) {
  if(!queues.has(row.account_id))queues.set(row.account_id,[]);
  queues.get(row.account_id).push(row);
 }
 const lists=[...queues.values()],out=[];
 for(let i=0;lists.some(l=>i<l.length);i++)for(const l of lists)if(i<l.length)out.push(l[i]);
 return out;
}

export async function runOperationSweep(deps,handlers=HANDLERS) {
 return sweepStaleOperations(deps,createVault(deps.config.tokenKey,deps.random),handlers);
}
