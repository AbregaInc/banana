import test from 'node:test';
import assert from 'node:assert/strict';
import {setup,device} from './helpers.js';
const operationID='10000000-0000-4000-8000-000000000001';
async function ready(s) {
 s.google.person('sign-in','sub-noor','noor@plan.example','refresh',{scopes:'https://www.googleapis.com/auth/gmail.modify'});
 const a=(await s.signIn('sign-in',device('device-noor'))).json;
 await s.db.run('INSERT INTO feature_access VALUES (?,?,1,NULL,?)',a.account.id,'email',s.now());
 return a;
}
const call=(s,a,extra={})=>s.call('POST','/v1/mail/operation',{session:a.session,body:{operationID,email:'noor@plan.example',id:'message',action:'modify',add:['STARRED'],remove:['UNREAD'],...extra}});
test('Mail changes are journaled and a lost response is reconciled without repeating a mutation',async()=>{
 const s=setup(),a=await ready(s);let labels=['UNREAD'],writes=0;
 s.google.mailMessage=async()=>({id:'message',labelIds:labels,historyId:'10'});
 s.google.mailMutation=async(token,r)=>{
  assert.equal((await s.db.first('SELECT state FROM provider_operations')).state,'running');
  writes++;labels=['STARRED'];throw new Error('response lost');
 };
 assert.equal((await call(s,a)).status,502);
 const recovered=await call(s,a);assert.equal(recovered.status,200);assert.deepEqual(recovered.json.labelIds,['STARRED']);assert.equal(writes,1);
 assert.equal((await call(s,a)).status,200);assert.equal(writes,1);
});
test('already-satisfied Mail intent needs no provider mutation',async()=>{
 const s=setup(),a=await ready(s);let writes=0;
 s.google.mailMessage=async()=>({id:'message',labelIds:['STARRED'],historyId:'10'});
 s.google.mailMutation=async()=>{writes++;};
 assert.equal((await call(s,a)).status,200);assert.equal(writes,0);
});
test('unknown Mail outcome blocks later writes on that message and revocation blocks recovery',async()=>{
 const s=setup(),a=await ready(s);let writes=0;
 s.google.mailMessage=async()=>({id:'message',labelIds:['UNREAD'],historyId:'10'});
 s.google.mailMutation=async()=>{writes++;throw new Error('network');};
 assert.equal((await call(s,a)).status,502);
 assert.equal((await call(s,a,{operationID:'20000000-0000-4000-8000-000000000002',add:[],remove:['STARRED']})).status,409);
 assert.equal(writes,1);
 await s.db.run('UPDATE feature_access SET enabled=0');
 assert.equal((await call(s,a)).status,403);
});
test('a lost Mail change that did not land is sent again, once, instead of being refused for good',async()=>{
 const s=setup(),a=await ready(s);let labels=['UNREAD'],writes=0;
 s.google.mailMessage=async()=>({id:'message',labelIds:labels,historyId:'10'});
 s.google.mailMutation=async()=>{writes++;if(writes===1)throw new Error('response lost');labels=['STARRED'];return {status:200,body:{id:'message',labelIds:labels}};};
 assert.equal((await call(s,a)).status,502);
 const settled=await call(s,a);assert.equal(settled.status,200);assert.deepEqual(settled.json.labelIds,['STARRED']);
 assert.equal(writes,2);
 assert.equal((await call(s,a)).status,200);assert.equal(writes,2);
});
test('a Mail change to a message Gmail no longer has is settled, not left uncertain',async()=>{
 const {GoogleError}=await import('../src/google.js');
 const s=setup(),a=await ready(s);let reads=0,writes=0;
 s.google.mailMessage=async()=>{reads++;if(reads===1)return {id:'message',labelIds:['UNREAD'],historyId:'10'};throw new GoogleError('mail message unavailable',404);};
 s.google.mailMutation=async()=>{writes++;throw new Error('response lost');};
 assert.equal((await call(s,a)).status,502);
 const gone=await call(s,a);assert.equal(gone.status,404);assert.equal(gone.json.bananaOperation?.state,'done');
 assert.equal((await call(s,a)).status,404);assert.equal(writes,1);
});
test('mail access never authorizes arbitrary provider sends or another linked account',async()=>{
 const s=setup(),a=await ready(s);
 assert.equal((await call(s,a,{action:'send'})).status,400);
 assert.equal((await call(s,a,{email:'other@plan.example'})).status,403);
 assert.equal((await call(s,a,{add:['UNREAD'],remove:['UNREAD']})).status,400);
});

test('old unsent edits release a lost response and later work without overwriting a newer result',async()=>{
 const {runOperationSweep,SWEEP_AFTER}=await import('../src/operation-sweep.js');
 const s=setup(),a=await ready(s),refresh=s.google.refresh;
 const op=n=>({operationID:operationID.slice(0,-1)+n});
 const writes=[];
 let labels=['UNREAD'];
 s.google.mailMessage=async()=>({id:'message',labelIds:labels,historyId:'10'});
 s.google.mailMutation=async(_,r)=>{
  writes.push(r.operationID);
  labels=[...labels.filter(x=>!r.remove.includes(x)),...r.add];
  if(r.operationID===op(4).operationID)throw new Error('response lost');
  return {status:200,body:{id:'message',labelIds:labels}};
 };
 s.google.refresh=async()=>{throw new Error('offline');};
 for(const n of [1,2]){assert.equal((await call(s,a,op(n))).status,502);s.advance(1);}
 await s.db.run('UPDATE provider_operations SET queue=NULL');
 s.google.refresh=refresh;
 assert.equal((await call(s,a,{...op(3),add:[],remove:['STARRED']})).status,200);
 s.advance(1);
 assert.equal((await call(s,a,{...op(4),add:['IMPORTANT'],remove:[]})).status,502);
 await s.db.run("UPDATE provider_operations SET state='running' WHERE operation_id=?",op(4).operationID);
 s.advance(1);
 assert.equal((await call(s,a,{...op(5),add:[],remove:['UNREAD']})).status,409);
 const sweep=()=>{s.advance(SWEEP_AFTER+1);return runOperationSweep(s.deps);};
 assert.equal((await sweep()).settled,1);
 assert.equal((await sweep()).settled,1);
 assert.deepEqual(writes,[op(4).operationID]);
 assert.equal((await sweep()).replayed,1);
 assert.deepEqual(writes,[op(4).operationID]);
 assert.equal((await sweep()).replayed,1);
 for(const n of [1,2]){
  const reply=await call(s,a,op(n));
  assert.equal(reply.status,412);
  assert.deepEqual(reply.json.bananaOperation,{id:op(n).operationID,state:'done'});
  assert.deepEqual((await call(s,a,op(n))).json,reply.json);
 }
 assert.deepEqual(labels,['IMPORTANT']);
 assert.deepEqual(writes,[op(4).operationID,op(5).operationID]);
 assert.equal((await s.db.first("SELECT count(*) n FROM provider_operations WHERE state<>'done'")).n,0);
});

test('a device resuming preparation cannot overwrite an intervening success',async()=>{
 const s=setup(),a=await ready(s),refresh=s.google.refresh;
 const started=Promise.withResolvers(),pause=Promise.withResolvers();
 let reads=0,writes=0;
 s.google.refresh=async token=>{started.resolve();await pause.promise;return refresh(token);};
 s.google.mailMessage=async()=>{reads++;return {id:'message',labelIds:['UNREAD'],historyId:'10'};};
 s.google.mailMutation=async()=>{writes++;return {status:200,body:{}};};
 const first=call(s,a);
 await started.promise;
 s.google.refresh=refresh;
 s.advance(2);
 const next=await call(s,a,{operationID:operationID.slice(0,-1)+'2',add:[],remove:['STARRED']});
 pause.resolve();
 assert.equal(next.status,200);
 const stale=await first;
 assert.equal(stale.status,412);
 assert.deepEqual(stale.json.bananaOperation,{id:operationID,state:'done'});
 assert.equal((await call(s,a)).status,412);
 assert.equal(reads,1);
 assert.equal(writes,0);
});
