import {sha256Hex} from './crypto.js';
export const operationFailure=(status,message)=>({status,body:{error:{code:status,message}}});
export const MOST_UNSENT=100, RECENT_UNSENT=10*60*1000;
export const MOST_HELD=1000;
export const KEEP_UNSENT=7*24*60*60*1000, KEEP_DONE=30*24*60*60*1000;

export async function forgetOldOperations(deps) {
 const t=deps.now();
 await deps.db.run("DELETE FROM provider_operations WHERE (state='pending' AND dispatch_cipher IS NULL AND updated_at<?) OR (state='done' AND updated_at<?)",
  t-KEEP_UNSENT,t-KEEP_DONE);
}
function sort(x) { return Array.isArray(x)?x.map(sort):x&&typeof x==='object'?Object.fromEntries(Object.keys(x).sort().map(k=>[k,sort(x[k])])):x; }
export const canonical=x=>JSON.stringify(sort(x));

const operationQueues=new Set(["mail","mail-draft","calendar"]);
export const ADMIT_SQL=`WITH waiting AS (
  SELECT queue, count(*) held, sum(created_at>?) recent
  FROM provider_operations INDEXED BY provider_operations_admission
  WHERE account_id=? AND state='pending' AND dispatch_cipher IS NULL GROUP BY queue
), capacity AS (
  SELECT coalesce(sum(held),0) held, coalesce(sum(recent),0) recent,
    count(CASE WHEN queue<>? THEN 1 END) others,
    count(CASE WHEN queue<>? AND recent>0 THEN 1 END) recent_others
  FROM waiting
)
INSERT OR IGNORE INTO provider_operations(account_id,operation_id,google_sub,resource_key,request_hash,request_cipher,state,created_at,updated_at,queue)
SELECT ?,?,?,?,?,?,'pending',?,?,? FROM capacity
WHERE held+max(0,?-others)<? AND recent+max(0,?-recent_others)<?`;

export async function providerOperation(deps,vault,options) {
 const {account,operationID,googleSub,provider,resource,request,enabled,prepare,prepareDispatch,dispatch,reconcile}=options;
 if(!await enabled())return operationFailure(403,'Feature access is unavailable.');
 const key=[account,operationID],aad='provider-operation:'+account;
 const hash=await sha256Hex(canonical({provider,request})),resourceKey=await sha256Hex(canonical({provider,resource}));
 const t=deps.now();
 const lookup=()=>deps.db.first("SELECT * FROM provider_operations WHERE account_id=? AND operation_id=?",...key);
 let row=await lookup();
 if(!row) {
  const queue=operationQueues.has(provider)?provider:null;
  const reserve=queue===null?0:operationQueues.size-1;
  await deps.db.run(ADMIT_SQL,t-RECENT_UNSENT,account,queue,queue,
   ...key,googleSub,resourceKey,hash,await vault.seal(aad,JSON.stringify(request)),t,t,queue,
   reserve,MOST_HELD,reserve,MOST_UNSENT);
  row=await lookup();
  if(!row) {
   const refusal=operationFailure(429,"Too many operations are waiting. Try again later.");
   if(queue)refusal.body.error.scope="operation_queue";
   return refusal;
  }
 }
 if(row.request_hash!==hash||row.google_sub!==googleSub)return operationFailure(409,'This operation identity belongs to a different request.');
 if(row.state==='done')return {status:row.response_status,body:JSON.parse(await vault.open(aad,row.response_cipher))};
 if(row.state==='running'&&row.lease_until>t)return operationFailure(409,'Operation is still running. Retry with the same operation identity.');
 const preparation=await prepare();
 if(preparation)return preparation;
 const save=async(answer,lease)=>{
  if(answer.status>=400)answer={...answer,body:{...answer.body,bananaOperation:{id:operationID,state:'done'}}};
  const result=await deps.db.run("UPDATE provider_operations SET state='done',response_status=?,response_cipher=?,updated_at=? WHERE account_id=? AND operation_id=? AND lease IS ?",
   answer.status,await vault.seal(aad,JSON.stringify(answer.body)),deps.now(),...key,lease);
  return result.changes?answer:operationFailure(409,'Outcome changed; read the operation again.');
 };
 let dispatchContext=row.dispatch_cipher?JSON.parse(await vault.open(aad,row.dispatch_cipher)):null;
 let retrySafe=false;
 if(row.state!=='pending') {
  try {
   const answer=dispatchContext===null?{retry:true}:await reconcile(dispatchContext);
   if(answer?.retry===true)retrySafe=true;
   else if(answer)return await save(answer,row.lease);
  }catch{}
  if(!retrySafe) {
  await deps.db.run("UPDATE provider_operations SET state='uncertain',updated_at=? WHERE account_id=? AND operation_id=? AND state='running' AND lease_until<=?",deps.now(),...key,deps.now());
  return operationFailure(409,'Outcome is not confirmed. The saved operation has not been repeated.');
  }
 }
 const lease=crypto.randomUUID();
 const claimed=await deps.db.run("UPDATE provider_operations SET state='running',lease=?,lease_until=?,updated_at=? WHERE account_id=? AND operation_id=? AND lease IS ? AND (state='pending' OR state='uncertain' OR (state='running' AND lease_until<=?)) AND NOT EXISTS (SELECT 1 FROM provider_operations other WHERE other.account_id=? AND other.resource_key=? AND other.operation_id<>? AND other.state IN ('running','uncertain'))",
  lease,t+60_000,t,...key,row.lease,t,account,resourceKey,operationID);
 if(!claimed.changes)return operationFailure(409,'An earlier operation on this item is still unresolved.');
 if(!await enabled()) {
  await deps.db.run("UPDATE provider_operations SET state='pending',lease=NULL,lease_until=NULL WHERE account_id=? AND operation_id=? AND lease=?",...key,lease);
  return operationFailure(403,'Feature access is unavailable.');
 }
 try {
  if(dispatchContext===null) {
   dispatchContext=prepareDispatch?await prepareDispatch({lease}):{};
   const persisted=await deps.db.run("UPDATE provider_operations SET dispatch_cipher=? WHERE account_id=? AND operation_id=? AND lease=? AND state='running'",
    await vault.seal(aad,JSON.stringify(dispatchContext)),...key,lease);
   if(!persisted.changes)return operationFailure(409,'Operation ownership changed before dispatch.');
  }
  const answer=await dispatch(dispatchContext);
  if(answer.status>=500||[408,429].includes(answer.status))throw new Error('provider outcome unknown');
  return await save(answer,lease);
 }catch{
  await deps.db.run("UPDATE provider_operations SET state='uncertain',updated_at=? WHERE account_id=? AND operation_id=? AND lease=? AND state='running'",deps.now(),...key,lease);
  return operationFailure(502,'Outcome is not confirmed. Retry with the same operation identity to reconcile.');
 }
}
