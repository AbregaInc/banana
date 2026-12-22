import {parseMailOperation,mailOperation} from './mail-operation.js';
import {parseCalendarOperation,calendarOperation} from './calendar-operation.js';
import {createVault} from './crypto.js';
import {jobAccounts,advanceJobCursor} from './job-accounts.js';
import {
 runPool,
 batchInChunks,
 clampConcurrency,
 DEFAULT_GOOGLE_CONCURRENCY,
 MAX_GOOGLE_CONCURRENCY,
 DB_BATCH_CHUNK,
} from './pool.js';

export const SWEEP_AFTER=5*60*1000;
export const SWEEP_BATCH=25, SWEEP_PER_ACCOUNT=10;
export const SWEEP_SCAN=400;
export const NEVER_REPLAY_UNSENT=0;

export const HANDLERS=[
 {parse:parseMailOperation,run:mailOperation,maxUnsentAge:null},
 {parse:parseCalendarOperation,run:calendarOperation,maxUnsentAge:NEVER_REPLAY_UNSENT},
];

export async function settleOperation(deps,vault,account,operationID,status,message,expected) {
 const body={error:{code:status,message},bananaOperation:{id:operationID,state:'done'}};
 if (!expected) return false;
 const result=await deps.db.run(`UPDATE provider_operations SET state='done',response_status=?,response_cipher=?,lease=NULL,lease_until=NULL,updated_at=?
   WHERE account_id=? AND operation_id=? AND state=? AND updated_at=? AND lease IS ? AND lease_until IS ? AND dispatch_cipher IS NULL`,
  status,await vault.seal('provider-operation:'+account,JSON.stringify(body)),deps.now(),account,operationID,expected.state,expected.updated_at,expected.lease,expected.lease_until);
 return Boolean(result.changes);
}

const eligible = `state IN ('pending','running','uncertain') AND sweep_after<=? AND
  ((state='pending' AND dispatch_cipher IS NULL AND updated_at<?) OR (state='running' AND lease_until<?) OR (state='uncertain' AND updated_at<?))`;
const DEFER_SQL="UPDATE provider_operations SET sweep_after=? WHERE account_id=? AND operation_id=? AND state=? AND updated_at=?";
export const ACCOUNTS_SQL=`SELECT DISTINCT account_id FROM provider_operations INDEXED BY provider_operations_sweep_order
  WHERE account_id>? AND ${eligible} ORDER BY account_id LIMIT ?`;
export const CANDIDATES_SQL=`SELECT po.account_id,po.operation_id,po.resource_key,po.created_at,po.state,po.updated_at,po.lease,po.lease_until,(po.dispatch_cipher IS NOT NULL) AS dispatched,
  EXISTS(SELECT 1 FROM provider_operations e WHERE e.account_id=po.account_id AND e.resource_key=po.resource_key AND e.created_at<=po.created_at AND e.state<>'done' AND (e.created_at<po.created_at OR e.operation_id<po.operation_id)) AS has_earlier,
  EXISTS(SELECT 1 FROM provider_operations s WHERE s.account_id=po.account_id AND s.resource_key=po.resource_key AND s.created_at>po.created_at AND s.state='done' AND s.response_status BETWEEN 200 AND 299) AS has_superseded
  FROM provider_operations po INDEXED BY provider_operations_sweep_order WHERE po.account_id=? AND ${eligible}
  ORDER BY po.created_at,po.operation_id LIMIT ?`;
export const EARLIER_SQL="SELECT 1 AS x FROM provider_operations WHERE account_id=? AND resource_key=? AND state<>'done' AND (created_at<? OR (created_at=? AND operation_id<?)) LIMIT 1";
export const SUPERSEDED_SQL="SELECT 1 AS x FROM provider_operations WHERE account_id=? AND resource_key=? AND created_at>? AND state='done' AND response_status BETWEEN 200 AND 299 LIMIT 1";

export async function sweepStaleOperations(deps,vault,handlers=HANDLERS) {
 const t=deps.now(),quiet=t-SWEEP_AFTER,out={replayed:0,settled:0,skipped:0,failed:0};
 const concurrency=clampConcurrency(deps.config?.operationSweepConcurrency??deps.config?.jobGoogleConcurrency,DEFAULT_GOOGLE_CONCURRENCY,MAX_GOOGLE_CONCURRENCY);
 const accounts=await jobAccounts(deps.db,'operations',SWEEP_BATCH,(after,limit)=>deps.db.all(ACCOUNTS_SQL,after,t,quiet,quiet,quiet,limit));
 await advanceJobCursor(deps.db, 'operations', accounts.at(-1));
 const perAccountCandidates=new Array(accounts.length);
 const perAccountLimit=accounts.length?Math.floor(SWEEP_SCAN/accounts.length):0;
 await runPool(accounts,concurrency,async(account,index)=>{
  perAccountCandidates[index]=await deps.db.all(CANDIDATES_SQL,account,t,quiet,quiet,quiet,perAccountLimit);
 });
 const candidates=perAccountCandidates.flat();
 const taken=new Set(),perAccount=new Map(),selected=[],deferrals=[];
 for(const row of interleave(candidates)) {
  if(selected.length>=SWEEP_BATCH)break;
  if((perAccount.get(row.account_id)??0)>=SWEEP_PER_ACCOUNT)continue;
  const item=row.account_id+'\n'+row.resource_key;
  if(taken.has(item))continue;
  if(row.has_earlier||row.has_superseded) {
   deferrals.push({sql:DEFER_SQL,params:[t+SWEEP_AFTER,row.account_id,row.operation_id,row.state,row.updated_at]});
   continue;
  }
  taken.add(item);
  perAccount.set(row.account_id,(perAccount.get(row.account_id)??0)+1);
  selected.push(row);
 }
 if(deferrals.length) await batchInChunks(deps.db,deferrals,DB_BATCH_CHUNK);
 await runPool(selected,concurrency,async(row)=>{
  try {
   const stored=await deps.db.first("SELECT request_cipher FROM provider_operations WHERE account_id=? AND operation_id=?",row.account_id,row.operation_id);
   const request=JSON.parse(await vault.open('provider-operation:'+row.account_id,stored.request_cipher));
   const handler=handlers.find(h=>h.parse(request));
   if(!handler){await deps.db.run(DEFER_SQL,t+24*60*60*1000,row.account_id,row.operation_id,row.state,row.updated_at);out.skipped++;return;}
   if(handler.maxUnsentAge!=null&&!row.dispatched&&t-row.created_at>handler.maxUnsentAge) {
    if(await settleOperation(deps,vault,row.account_id,row.operation_id,412,'This changed since you made your edit. Open it again, then make yours.',row))out.settled++;
    return;
   }
   const answer=await handler.run(deps,vault,row.account_id,request);
   if(answer?.status>=200&&answer.status<300)out.replayed++;else out.failed++;
  } catch { out.failed++; }
 });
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
