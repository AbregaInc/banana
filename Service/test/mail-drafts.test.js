import test from 'node:test';
import {createHash} from 'node:crypto';
import {
 mailPartsReady,
 removeMailParts,
 sweepMailParts,
 MAIL_PARTS_R2_CONCURRENCY,
 MAIL_UPLOADS_READY_SQL,
 MAIL_UPLOADS_MARK_DELETING_SQL,
 MAIL_UPLOADS_DELETING_SQL,
 MAIL_UPLOADS_DELETE_OPERATION_SQL,
 MAIL_UPLOADS_DELETE_CHUNK_SQL,
} from '../src/mail-uploads.js';
import assert from 'node:assert/strict';
import {setup,device} from './helpers.js';
import {createVault} from '../src/crypto.js';
const first='10000000-0000-4000-8000-000000000001',second='20000000-0000-4000-8000-000000000002',third='30000000-0000-4000-8000-000000000003';
const content=()=>({from:{address:'noor@plan.example',name:'Noor'},to:[{address:'reader@plan.example'}],cc:[],bcc:[],subject:'Private draft',plain:'Private body',html:'<p>Private body</p>',attachments:[]});
async function ready(){
 const s=setup();s.google.person('signin','sub-noor','noor@plan.example','refresh',{scopes:'https://www.googleapis.com/auth/gmail.modify'});
 const a=(await s.signIn('signin',device('device-noor'))).json;
 await s.db.run('INSERT INTO feature_access VALUES (?,?,1,NULL,?)',a.account.id,'email',s.now());
 const call=(action,extra={})=>s.call('POST','/v1/mail/draft',{session:a.session,body:{email:'noor@plan.example',operationID:first,action,...extra}});
 let writes=0,sends=0,deletes=0;const drafts=new Map(),sent=new Map();
 s.google.mailDraftUpload=async(token,action,metadata,mime)=>{
  const raw=await new Response(mime).text();writes++;
  const id=action==='create'?'gmail-draft':metadata.id;
  const draft={id,message:{id:`message-${writes}`,threadId:'thread',labelIds:['DRAFT'],payload:{headers:[{name:'Message-ID',value:raw.match(/Message-ID:\s*(<[^>]+>)/)[1]}]}},snapshot:{raw}};
  drafts.set(id,draft);return {status:200,body:structuredClone(draft)};
 };
 s.google.mailDraftGet=async(token,id)=>structuredClone(drafts.get(id)??null);
 s.google.mailFindDraft=async(token,messageID)=>{const d=[...drafts.values()].filter(x=>x.message.payload.headers[0].value===messageID);return d.length===1?{status:200,body:structuredClone(d[0])}:null;};
 s.google.mailDraftSend=async(token,id)=>{sends++;const d=drafts.get(id);if(!d)return {status:404,body:{error:'missing'}};drafts.delete(id);const message={id:'sent-message',threadId:'thread',labelIds:['SENT']};sent.set(d.message.payload.headers[0].value,message);return {status:200,body:message};};
 s.google.mailDraftDelete=async(token,id)=>{deletes++;drafts.delete(id);return {status:200,body:{deleted:true}};};
 s.google.mailFindSent=async(token,id)=>sent.has(id)?{status:200,body:sent.get(id)}:null;
 return {s,a,call,drafts,sent,counts:()=>({writes,sends,deletes})};
}
const create=t=>t.call('create',{content:content()});
const edit=(t,extra={})=>t.call('update',{operationID:second,id:'gmail-draft',expectedMessageID:'message-1',content:{...content(),plain:'Edited'},...extra});
test('save creates a real Gmail draft immediately; acknowledged content is not a Banana draft store',async()=>{
 const t=await ready();const r=await create(t);assert.equal(r.status,200);assert.equal(r.json.id,'gmail-draft');
 assert.match(t.drafts.get('gmail-draft').snapshot.raw,/Private body/);
 assert.equal((await t.s.db.first('SELECT count(*) AS n FROM mail_drafts')).n,0);
 const row=await t.s.db.first('SELECT * FROM provider_operations');
 const vault=createVault(t.s.deps.config.tokenKey,t.s.deps.random);
 assert.equal(JSON.parse(await vault.open('provider-operation:'+t.a.account.id,row.request_cipher)).content,undefined);
 assert.equal(r.json.snapshot,undefined);assert.equal(r.json.message.payload,undefined);
 assert.equal((await create(t)).status,200);assert.equal(t.counts().writes,1);
});
test('two devices updating one observed Gmail revision cannot overwrite each other',async()=>{
 const t=await ready();await create(t);
 const results=await Promise.all([edit(t),edit(t,{operationID:third,content:{...content(),plain:'Other device'}})]);
 assert.equal(results.filter(x=>x.status===200).length,1);assert.equal(results.filter(x=>x.status===409).length,1);assert.equal(t.counts().writes,2);
 const loser=results[0].status===409?{}:{operationID:third,content:{...content(),plain:'Other device'}};
 assert.equal((await edit(t,loser)).status,409);
 assert.equal(t.counts().writes,2);
});
test('external Gmail edit is detected before dispatch and failed local content stays recoverable',async()=>{
 const t=await ready();await create(t);t.drafts.get('gmail-draft').message.id='external-version';
 assert.equal((await edit(t)).status,409);assert.equal(t.counts().writes,1);
 const row=await t.s.db.first('SELECT request_cipher FROM provider_operations WHERE operation_id=?',second);
 const vault=createVault(t.s.deps.config.tokenKey,t.s.deps.random);
 assert.equal(JSON.parse(await vault.open('provider-operation:'+t.a.account.id,row.request_cipher)).content.plain,'Edited');
});
test('lost create and update replies reconcile through Gmail without writing another copy',async()=>{
 const t=await ready();const upload=t.s.google.mailDraftUpload;
 t.s.google.mailDraftUpload=async(...args)=>{await upload(...args);throw new Error('lost acknowledgement');};
 assert.equal((await create(t)).status,502);assert.equal((await create(t)).status,200);assert.equal(t.counts().writes,1);
 assert.equal((await edit(t)).status,502);assert.equal((await edit(t)).status,200);assert.equal(t.counts().writes,2);
 assert.equal((await create(t)).json.requiresReview,true);
 assert.equal((await edit(t)).json.requiresReview,true);
});
test('an uncertain update fences later device writes even if Gmail reads are delayed',async()=>{
 const t=await ready();await create(t);t.s.google.mailDraftUpload=async()=>{throw new Error('unknown');};
 assert.equal((await edit(t)).status,502);assert.equal((await edit(t)).status,409);
 assert.equal((await edit(t,{operationID:third})).status,409);assert.equal(t.counts().writes,1);
});
test('send consumes the existing Gmail draft without creating or uploading another draft',async()=>{
 const t=await ready();await create(t);
 const r=await t.call('send',{operationID:second,id:'gmail-draft',expectedMessageID:'message-1'});
 assert.equal(r.status,200);assert.equal(r.json.id,'sent-message');assert.deepEqual(t.counts(),{writes:1,sends:1,deletes:0});
 assert.equal((await t.call('send',{operationID:second,id:'gmail-draft',expectedMessageID:'message-1'})).status,200);assert.equal(t.counts().sends,1);
});
test('lost send replies never resend; delayed Sent evidence leaves a durable unknown outcome',async()=>{
 const t=await ready();await create(t);const send=t.s.google.mailDraftSend,find=t.s.google.mailFindSent;
 t.s.google.mailDraftSend=async(...args)=>{await send(...args);throw new Error('lost');};t.s.google.mailFindSent=async()=>null;
 const request={operationID:second,id:'gmail-draft',expectedMessageID:'message-1'};
 assert.equal((await t.call('send',request)).status,502);assert.equal((await t.call('send',request)).status,409);
 assert.equal((await t.call('send',{...request,operationID:third})).status,409);assert.equal(t.counts().sends,1);
 t.s.google.mailFindSent=find;assert.equal((await t.call('send',request)).status,200);assert.equal(t.counts().sends,1);
});
test('delete removes the Gmail draft and recovers a lost reply without another delete',async()=>{
 const t=await ready();await create(t);const remove=t.s.google.mailDraftDelete;
 t.s.google.mailDraftDelete=async(...args)=>{await remove(...args);throw new Error('lost');};
 const request={operationID:second,id:'gmail-draft',expectedMessageID:'message-1'};
 assert.equal((await t.call('delete',request)).status,502);assert.equal((await t.call('delete',request)).status,200);
 assert.equal(t.drafts.size,0);assert.equal(t.counts().deletes,1);
});
test('reads use Gmail including drafts created outside Banana',async()=>{
 const t=await ready();t.s.deps.sleep=async ms=>t.s.advance(ms);t.s.google.mailRead=async(token,request)=>({status:200,body:request.resource==='drafts'?{drafts:[{id:'external'}]}:{id:'external',message:{id:'outside',raw:'body'}}});
 const read=body=>t.s.call('POST','/v1/mail/read',{session:t.a.session,body:{email:'noor@plan.example',query:[],...body}});
 assert.equal((await read({resource:'drafts'})).json.drafts[0].id,'external');
 assert.equal((await read({resource:'draft',id:'external',query:[{name:'format',value:'raw'}]})).json.message.raw,'body');
});
test('no timer-owned mailbox, no attachment loss, no unversioned mutation or other-account access',async()=>{
 const t=await ready();
 for(const action of ['save','queue','cancel','deliver'])assert.equal((await t.call(action)).status,400);
 assert.equal((await t.call('update',{id:'gmail-draft',content:content()})).status,400);
 assert.equal((await t.call('create',{email:'other@plan.example',content:{...content(),from:{address:'other@plan.example'}}})).status,403);
 assert.equal((await t.call('create',{content:{...content(),attachments:[{name:'file',mimeType:'text/plain',bytes:1,chunks:['a'.repeat(64)]}]}})).status,409);
 await t.s.db.run('UPDATE feature_access SET enabled=0');assert.equal((await create(t)).status,403);assert.equal(t.counts().writes,0);
});

const hash=bytes=>createHash('sha256').update(bytes).digest('hex');
const upload=(t,operation,bytes,sha=hash(bytes),email='noor@plan.example')=>t.s.app.request(`/v1/mail/attachment/${operation}/${sha}`,{
 method:'PUT',headers:{authorization:`Bearer ${t.a.session}`,'X-Banana-Mail-Account':email},body:bytes});
test('attachment parts are verified, streamed to Gmail, and removed after acknowledgement',async()=>{
 const t=await ready(),bytes=Buffer.from('Private attachment bytes');
 assert.equal((await upload(t,first,bytes,'a'.repeat(64))).status,400);
 assert.equal((await upload(t,first,bytes,hash(bytes),'other@plan.example')).status,403);
 assert.equal((await upload(t,first,Buffer.alloc(1024*1024+1))).status,413);
 assert.equal((await upload(t,first,bytes)).status,204);
 assert.equal((await upload(t,first,bytes)).status,204);
 const composition={...content(),attachments:[{name:'notes.txt',mimeType:'text/plain',bytes:bytes.length,chunks:[hash(bytes)]}]};
 const saved=await t.call('create',{content:composition});assert.equal(saved.status,200);
 const raw=t.drafts.get('gmail-draft').snapshot.raw;
 assert.match(raw,/filename=notes.txt/);assert.ok(raw.includes(bytes.toString('base64')));
 assert.equal((await t.s.db.first('SELECT count(*) AS n FROM mail_uploads')).n,0);
 assert.equal((await t.s.deps.blobs.list('mail-pending/')).length,0);
 assert.equal((await upload(t,first,bytes)).status,204);
 assert.equal((await t.s.deps.blobs.list('mail-pending/')).length,0);
});
test('unknown Gmail writes retain attachment parts until read-only reconciliation',async()=>{
 const t=await ready(),bytes=Buffer.from('Keep until confirmed');await upload(t,first,bytes);
 const composition={...content(),attachments:[{name:'notes.txt',mimeType:'text/plain',bytes:bytes.length,chunks:[hash(bytes)]}]};
 const original=t.s.google.mailDraftUpload;t.s.google.mailDraftUpload=async(...args)=>{await original(...args);throw new Error('lost reply');};
 assert.equal((await t.call('create',{content:composition})).status,502);
 t.s.advance(2*24*60*60*1000);await sweepMailParts(t.s.deps);
 assert.equal((await t.s.deps.blobs.list('mail-pending/')).length,1);
 assert.equal((await t.call('create',{content:composition})).status,200);
 assert.equal(t.counts().writes,1);assert.equal((await t.s.deps.blobs.list('mail-pending/')).length,0);
});
test('orphan attachment parts expire and cannot be used by another operation',async()=>{
 const t=await ready(),bytes=Buffer.from('Abandoned');await upload(t,first,bytes);
 const composition={...content(),attachments:[{name:'notes.txt',mimeType:'text/plain',bytes:bytes.length,chunks:[hash(bytes)]}]};
 assert.equal((await t.call('create',{operationID:second,content:composition})).status,409);
 assert.equal(t.counts().writes,0);
 t.s.advance(2*24*60*60*1000);await sweepMailParts(t.s.deps);
 assert.equal((await t.s.deps.blobs.list('mail-pending/')).length,0);
 assert.equal((await t.s.db.first('SELECT count(*) AS n FROM mail_uploads')).n,0);
});
test('an upload finishing after cleanup cannot leave an untracked object',async()=>{
 const t=await ready(),bytes=Buffer.from('Interrupted upload');
 const put=t.s.deps.blobs.put.bind(t.s.deps.blobs);
 t.s.deps.blobs.put=async(...args)=>{
  await t.s.db.run('DELETE FROM mail_uploads');
  return put(...args);
 };
 assert.equal((await upload(t,first,bytes)).status,409);
 assert.equal((await t.s.deps.blobs.list('mail-pending/')).length,0);
});
test('attachment reservations enforce the account quota before writing objects',async()=>{
 const t=await ready(),bytes=Buffer.from('Over quota');
 for(let i=0;i<100;i++) await t.s.db.run("INSERT INTO mail_uploads VALUES (?,?,?,?, 'uploading',?)",t.a.account.id,second,i.toString(16).padStart(64,'0'),1024*1024,t.s.now());
 assert.equal((await upload(t,first,bytes)).status,413);
 assert.equal((await t.s.deps.blobs.list('mail-pending/')).length,0);
});

const readDraft=async(t,{id='gmail-draft',origin=true,format='full',resource='draft',account=t.a}={})=>{
 const body={resource,email:'noor@plan.example',id,query:[{name:'format',value:format}]};
 if(origin)body.includeDraftOrigin=true;
 const response=await t.s.app.request('/v1/mail/read',{method:'POST',
  headers:{authorization:'Bearer '+account.session,'content-type':'application/json'},body:JSON.stringify(body)});
 return {status:response.status,hint:response.headers.get('X-Banana-Overnight-Revision'),text:await response.text()};
};
const reply=()=>({content:{...content(),threadID:'thread',inReplyTo:'<original@plan.example>'},overnight:true});
function streamDraft(t){
 const raw=' {"id":"gmail-draft","message":{"id":"message-1","labelIds":["DRAFT"]}}\n';
 t.s.deps.sleep=async ms=>t.s.advance(ms);
 t.s.google.mailRead=async(_token,request)=>{
  assert.equal(request.includeDraftOrigin,undefined);
  return {status:200,stream:new ReadableStream({start(stream){
   stream.enqueue(new TextEncoder().encode(raw.slice(0,7)));
   stream.enqueue(new TextEncoder().encode(raw.slice(7)));
   stream.close();
  }})};
 };
 return raw;
}
test('a confirmed overnight reply supplies a private revision with the unchanged Gmail stream',async()=>{
 const t=await ready(),raw=streamDraft(t);
 const result=await t.call('create',reply());
 assert.equal(result.status,200);
 assert.deepEqual(Object.keys(result.json).sort(),['id','message']);
 const sent=t.drafts.get('gmail-draft').snapshot.raw;
 assert.doesNotMatch(sent,/overnight|draft[-_ ]?origin|banana[-_ ]?(?:ai|draft)|generated by/i);
 assert.deepEqual(await readDraft(t),{status:200,hint:'message-1',text:raw});
 assert.equal((await readDraft(t,{origin:false})).hint,null);
 assert.equal((await readDraft(t,{id:'different'})).hint,null);
 assert.equal((await readDraft(t,{format:'metadata'})).hint,null);
 assert.equal((await t.call('create',reply())).status,200);
 assert.equal(t.counts().writes,1);
 assert.equal((await readDraft(t)).hint,'message-1');
 const {overnight,...manual}=reply();
 assert.equal((await t.call('create',manual)).status,200);
 assert.equal(t.counts().writes,1);
 assert.equal((await readDraft(t)).hint,'message-1');
 t.s.advance(1);
 assert.equal((await edit(t)).status,200);
 assert.equal((await readDraft(t)).hint,null);
});
test('identical human mail, unrelated requests and missing receipts get no attribution',async()=>{
 const t=await ready(),raw=streamDraft(t);
 const {overnight,...manual}=reply();
 assert.equal((await readDraft(t)).hint,null);
 assert.equal((await t.call('create',manual)).status,200);
 assert.deepEqual(await readDraft(t),{status:200,hint:null,text:raw});
 assert.equal((await t.call('create',reply())).status,200);
 assert.equal((await readDraft(t)).hint,null);
 assert.equal(t.counts().writes,1);
 assert.equal((await edit(t,{overnight:true})).status,400);
 assert.equal((await t.call('send',{operationID:second,id:'gmail-draft',expectedMessageID:'message-1',overnight:true})).status,400);
 assert.equal(t.counts().sends,0);
 const fresh=await ready();
 assert.equal((await fresh.call('create',{content:content(),overnight:true})).status,400);
 assert.equal(fresh.counts().writes,0);
});
test('the original sealed intent determines attribution after a failure before dispatch',async()=>{
 for(const prepared of [true,false]){
  const t=await ready();streamDraft(t);
  const refresh=t.s.google.refresh;
  t.s.google.refresh=async()=>{throw new Error('not yet connected');};
  const {overnight,...manual}=reply();
  assert.equal((await t.call('create',prepared?reply():manual)).status,502);
  assert.equal(t.counts().writes,0);
  t.s.google.refresh=refresh;
  const answer=await t.call('create',prepared?manual:reply());
  assert.equal(answer.status,200);
  assert.equal(answer.json.requiresReview,undefined);
  assert.equal((await readDraft(t)).hint,prepared?'message-1':null);
  assert.equal(t.counts().writes,1);
 }
});
test('a lost upload response reconciles without certifying a body by RFC Message-ID',async()=>{
 const t=await ready();streamDraft(t);
 const write=t.s.google.mailDraftUpload;
 t.s.google.mailDraftUpload=async(...args)=>{await write(...args);throw new Error('lost response');};
 assert.equal((await t.call('create',reply())).status,502);
 const stored=t.drafts.get('gmail-draft');
 stored.message.id='newer';
 for(let i=0;i<2;i++){
  const result=await t.call('create',reply());
  assert.equal(result.status,200);
  assert.equal(result.json.message.id,'newer');
  assert.equal(result.json.requiresReview,true);
 }
 assert.equal((await readDraft(t)).hint,null);
 assert.equal(t.counts().writes,1);
});
test('an expired or unreadable draft receipt never blocks the original read',async()=>{
 const t=await ready(),raw=streamDraft(t);
 assert.equal((await t.call('create',reply())).status,200);
 assert.equal((await readDraft(t)).hint,'message-1');
 const original=t.s.db.first.bind(t.s.db);
 t.s.db.first=async(sql,...args)=>{
  if(sql.includes('provider_operations_item'))throw new Error('receipt unavailable');
  return original(sql,...args);
 };
 assert.deepEqual(await readDraft(t),{status:200,hint:null,text:raw});
 t.s.db.first=original;
 await t.s.db.run('UPDATE provider_operations SET updated_at=? WHERE account_id=?',t.s.now()-31*86400000,t.a.account.id);
 assert.deepEqual(await readDraft(t),{status:200,hint:null,text:raw});
});
test('receipt lookup uses the indexed item of this account and never scans operations',async()=>{
 const {draftReceiptSQL,savedDraftSQL}=await import('../src/mail-draft-origin.js');
 const {db}=setup();
 for(const sql of [draftReceiptSQL,savedDraftSQL]){
  const plan=(await db.all('EXPLAIN QUERY PLAN '+sql,...Array(sql.split('?').length-1).fill(1))).map(r=>r.detail).join('\n');
  if(sql===draftReceiptSQL)assert.match(plan,/SEARCH provider_operations USING INDEX provider_operations_item \(account_id=\? AND resource_key=\?\)/);
  else assert.match(plan,/SEARCH provider_operations USING INDEX .* \(account_id=\? AND operation_id=\?\)/);
  assert.doesNotMatch(plan,/SCAN provider_operations|TEMP B-TREE/i);
 }
});
test('draft attribution cannot cross the account or grant and stays in the sealed receipt',async()=>{
 const {overnightRevision,draftResource}=await import('../src/mail-draft-origin.js');
 const t=await ready(),account=t.a.account.id;
 const raw=streamDraft(t);
 const {s}=t;
 const vault=createVault(s.deps.config.tokenKey,s.deps.random);
 assert.equal((await t.call('create',reply())).status,200);
 const fields=await s.db.first('SELECT * FROM provider_operations WHERE account_id=? AND operation_id=?',account,first);
 assert.equal(fields.resource_key,await draftResource(fields.google_sub,'gmail-draft'));
 assert.doesNotMatch(JSON.stringify(fields),/overnight|Private body|gmail-draft/);
 assert.equal(await overnightRevision(s.deps,vault,account,fields.google_sub,'gmail-draft'),'message-1');
 assert.equal(await overnightRevision(s.deps,vault,account,'unrelated','gmail-draft'),null);
 assert.equal(await overnightRevision(s.deps,vault,'unrelated',fields.google_sub,'gmail-draft'),null);
 await s.db.run('UPDATE provider_operations SET response_cipher=? WHERE account_id=? AND operation_id=?','invalid',account,first);
 assert.deepEqual(await readDraft(t),{status:200,hint:null,text:raw});
 await s.db.run('DELETE FROM feature_access WHERE account_id=?',account);
 const missing=await readDraft(t);
 assert.equal(missing.status,403);
 assert.equal(missing.hint,null);
});
test('manual updates and a confirmed create keep distinct operation identities',async()=>{
 const t=await ready(),{s}=t;streamDraft(t);
 assert.equal((await t.call('create',reply())).status,200);
 const before=await s.db.first('SELECT * FROM provider_operations WHERE operation_id=?',first);
 s.advance(5);
 assert.equal((await edit(t)).status,200);
 const after=await s.db.first('SELECT * FROM provider_operations WHERE operation_id=?',second);
 assert.equal(before.resource_key,after.resource_key);
 assert.notEqual(before.request_hash,after.request_hash);
 assert.equal((await t.call('create',reply())).status,200);
 assert.equal((await readDraft(t)).hint,null);
 assert.equal(t.counts().writes,2);
 assert.equal((await s.db.first('SELECT request_hash FROM provider_operations WHERE operation_id=?',first)).request_hash,before.request_hash);
});

test('mailPartsReady skips storage for empty attachments, rejects metadata mismatches before R2, deduplicates chunks, and stops early on R2 mismatch',async()=>{
 const t=await ready();
 const account=t.a.account.id;
 let dbCalls=0,headCalls=0;
 const wrapDb=method=>{
  const original=t.s.db[method].bind(t.s.db);
  t.s.db[method]=async(sql,...args)=>{
   if(String(sql).includes('mail_uploads'))dbCalls++;
   return original(sql,...args);
  };
 };
 wrapDb('all');wrapDb('first');wrapDb('run');
 const originalHead=t.s.deps.blobs.head.bind(t.s.deps.blobs);
 t.s.deps.blobs.head=async key=>{
  headCalls++;
  return originalHead(key);
 };

 assert.equal(await mailPartsReady(t.s.deps,account,first,[]),true);
 assert.equal(dbCalls,0);
 assert.equal(headCalls,0);

 const aBytes=Buffer.from('chunk-a'),bBytes=Buffer.from('chunk-b');
 assert.equal((await upload(t,first,aBytes)).status,204);
 assert.equal((await upload(t,first,bBytes)).status,204);

 dbCalls=0;headCalls=0;
 assert.equal(await mailPartsReady(t.s.deps,account,first,[
  {name:'missing.txt',mimeType:'text/plain',bytes:aBytes.length+1,chunks:[hash(aBytes),'f'.repeat(64)]},
 ]),false);
 assert.equal(dbCalls,1);
 assert.equal(headCalls,0);

 dbCalls=0;headCalls=0;
 assert.equal(await mailPartsReady(t.s.deps,account,first,[
  {name:'wrong-size.txt',mimeType:'text/plain',bytes:aBytes.length+5,chunks:[hash(aBytes)]},
 ]),false);
 assert.equal(dbCalls,1);
 assert.equal(headCalls,0);

 dbCalls=0;headCalls=0;
 assert.equal(await mailPartsReady(t.s.deps,account,first,[
  {name:'one.txt',mimeType:'text/plain',bytes:aBytes.length+bBytes.length,chunks:[hash(aBytes),hash(bBytes)]},
  {name:'two.txt',mimeType:'text/plain',bytes:aBytes.length,chunks:[hash(aBytes)]},
 ]),true);
 assert.equal(dbCalls,1);
 assert.equal(headCalls,2);

 const manyChunks=[];
 for(let i=0;i<24;i++) {
  const bytes=Buffer.from(`part-${i}`);
  assert.equal((await upload(t,second,bytes)).status,204);
  manyChunks.push({hash:hash(bytes),bytes:bytes.length});
 }
 const missingHash=manyChunks[0].hash;
 t.s.deps.blobs.head=async key=>{
  headCalls++;
  await new Promise(resolve=>setTimeout(resolve,5));
  if(key.endsWith('/'+missingHash))return null;
  return originalHead(key);
 };
 dbCalls=0;headCalls=0;
 const composition={
  ...content(),
  attachments:[{
   name:'corrupt.bin',
   mimeType:'application/octet-stream',
   bytes:manyChunks.reduce((sum,c)=>sum+c.bytes,0),
   chunks:manyChunks.map(c=>c.hash),
  }],
 };
 assert.equal((await t.call('create',{operationID:second,content:composition})).status,409);
 assert.equal(dbCalls,1);
 assert.ok(headCalls<=MAIL_PARTS_R2_CONCURRENCY,`expected early stop on first R2 mismatch, got ${headCalls} head calls`);
});

test('removeMailParts marks deleting before R2 removal, batches confirmed deletes on partial failure, and leaves failed rows for sweepMailParts',async()=>{
 const t=await ready();
 const account=t.a.account.id;
 const chunkHashes=[];
 for(let i=0;i<60;i++) {
  const bytes=Buffer.from(`cleanup-part-${i}`);
  assert.equal((await upload(t,first,bytes)).status,204);
  chunkHashes.push(hash(bytes));
 }
 const failing=new Set([chunkHashes[3],chunkHashes[27],chunkHashes[55]]);
 const originalDelete=t.s.deps.blobs.delete.bind(t.s.deps.blobs);
 const originalBatch=t.s.db.batch.bind(t.s.db);
 let sawDeleteBeforeAllMarked=false;
 let checkedMarkOrder=false;
 let batchCalls=0;
 t.s.db.batch=async list=>{
  batchCalls++;
  return originalBatch(list);
 };
 t.s.deps.blobs.delete=async key=>{
  if(!checkedMarkOrder) {
   checkedMarkOrder=true;
   const notDeleting=await t.s.db.first("SELECT count(*) AS n FROM mail_uploads WHERE account_id=? AND operation_id=? AND state<>'deleting'",account,first);
   if(notDeleting.n>0)sawDeleteBeforeAllMarked=true;
  }
  const chunkHash=key.split('/').pop();
  if(failing.has(chunkHash))throw new Error('transient R2 error');
  return originalDelete(key);
 };

 await assert.rejects(()=>removeMailParts(t.s.deps,account,first),/transient R2 error/);
 assert.equal(sawDeleteBeforeAllMarked,false);
 assert.equal(batchCalls,2);

 const remaining=await t.s.db.all('SELECT chunk_hash, state FROM mail_uploads WHERE account_id=? AND operation_id=?',account,first);
 assert.deepEqual(remaining.map(r=>r.chunk_hash).sort(),[...failing].sort());
 assert.ok(remaining.every(r=>r.state==='deleting'));

 t.s.deps.blobs.delete=originalDelete;
 t.s.advance(2*24*60*60*1000);
 await sweepMailParts(t.s.deps);
 assert.equal((await t.s.db.first('SELECT count(*) AS n FROM mail_uploads')).n,0);
 assert.equal((await t.s.deps.blobs.list('mail-pending/')).length,0);
});

test('POST /v1/mail/draft batches D1 queries and bounds R2 concurrency for 25-chunk and 100-chunk drafts',async()=>{
 for(const [chunkCount,maxWaves] of [[25,12],[100,30]]) {
  const t=await ready();
  const op=chunkCount===25?first:second;
  const chunks=[];
  for(let i=0;i<chunkCount;i++) {
   const bytes=Buffer.from(`draft-${chunkCount}-chunk-${i}`);
   assert.equal((await upload(t,op,bytes)).status,204);
   chunks.push({hash:hash(bytes),bytes:bytes.length});
  }
  const composition={
   ...content(),
   attachments:[{
    name:`bundle-${chunkCount}.bin`,
    mimeType:'application/octet-stream',
    bytes:chunks.reduce((sum,c)=>sum+c.bytes,0),
    chunks:chunks.map(c=>c.hash),
   }],
  };

  let readyDbQueries=0,removeDbQueries=0;
  let headCalls=0,deleteCalls=0;
  let headInFlight=0,peakHeadConcurrency=0;
  let deleteInFlight=0,peakDeleteConcurrency=0;
  let completedWave=0;
  const trackWave=async fn=>{
   const myWave=completedWave+1;
   const result=await fn();
   if(myWave>completedWave)completedWave=myWave;
   return result;
  };

  const wrapDb=method=>{
   const original=t.s.db[method].bind(t.s.db);
   t.s.db[method]=async(sql,...args)=>{
    if(String(sql).includes('mail_uploads')) {
     return trackWave(async()=>{
      if(String(sql).includes("state='ready'"))readyDbQueries++;
      else removeDbQueries++;
      return original(sql,...args);
     });
    }
    return original(sql,...args);
   };
  };
  wrapDb('all');wrapDb('first');wrapDb('run');

  const originalHead=t.s.deps.blobs.head.bind(t.s.deps.blobs);
  t.s.deps.blobs.head=async key=>trackWave(async()=>{
   headCalls++;
   headInFlight++;
   if(headInFlight>peakHeadConcurrency)peakHeadConcurrency=headInFlight;
   try {
    await new Promise(resolve=>setTimeout(resolve,5));
    return await originalHead(key);
   } finally {
    headInFlight--;
   }
  });

  const originalDelete=t.s.deps.blobs.delete.bind(t.s.deps.blobs);
  t.s.deps.blobs.delete=async key=>trackWave(async()=>{
   deleteCalls++;
   deleteInFlight++;
   if(deleteInFlight>peakDeleteConcurrency)peakDeleteConcurrency=deleteInFlight;
   try {
    await new Promise(resolve=>setTimeout(resolve,5));
    return await originalDelete(key);
   } finally {
    deleteInFlight--;
   }
  });

  const response=await t.call('create',{operationID:op,content:composition});
  assert.equal(response.status,200);
  assert.equal(readyDbQueries,1);
  assert.equal(removeDbQueries,3);
  assert.equal(headCalls,chunkCount);
  assert.equal(deleteCalls,chunkCount);
  assert.ok(peakHeadConcurrency>1&&peakHeadConcurrency<=MAIL_PARTS_R2_CONCURRENCY,
   `expected bounded head concurrency in (1, ${MAIL_PARTS_R2_CONCURRENCY}], got ${peakHeadConcurrency}`);
  assert.ok(peakDeleteConcurrency>1&&peakDeleteConcurrency<=MAIL_PARTS_R2_CONCURRENCY,
   `expected bounded delete concurrency in (1, ${MAIL_PARTS_R2_CONCURRENCY}], got ${peakDeleteConcurrency}`);
  assert.ok(completedWave<=maxWaves,`expected <= ${maxWaves} waves for ${chunkCount} chunks, got ${completedWave}`);
  assert.equal((await t.s.db.first('SELECT count(*) AS n FROM mail_uploads')).n,0);
  assert.equal((await t.s.deps.blobs.list('mail-pending/')).length,0);
 }
});

test('mail upload batch queries use the mail_uploads primary key index with no table scans or temp B-trees',async()=>{
 const {db}=setup();
 for(const sql of [
  MAIL_UPLOADS_READY_SQL,
  MAIL_UPLOADS_MARK_DELETING_SQL,
  MAIL_UPLOADS_DELETING_SQL,
  MAIL_UPLOADS_DELETE_OPERATION_SQL,
  MAIL_UPLOADS_DELETE_CHUNK_SQL,
 ]) {
  const plan=(await db.all('EXPLAIN QUERY PLAN '+sql,...Array(sql.split('?').length-1).fill('x'))).map(r=>r.detail).join('\n');
  assert.match(plan,/SEARCH mail_uploads USING (?:COVERING )?INDEX sqlite_autoindex_mail_uploads_1 \(account_id=\? AND operation_id=\?/);
  assert.doesNotMatch(plan,/SCAN mail_uploads|TEMP B-TREE/i);
 }
});
