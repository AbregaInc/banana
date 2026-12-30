import {mailWriteLink} from './mail-grant.js';
import {sha256Hex} from './crypto.js';
import {batchInChunks,clampConcurrency,DB_BATCH_CHUNK,DEFAULT_MAILBOX_ARM_CONCURRENCY,deleteBlobs,runPool} from './pool.js';
const UUID=/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/;
const SHA=/^[0-9a-f]{64}$/;
const CHUNK=1024*1024, QUOTA=100*CHUNK, DAY=24*60*60*1000;
export const MAIL_PARTS_R2_CONCURRENCY=DEFAULT_MAILBOX_ARM_CONCURRENCY;
export const MAIL_UPLOADS_READY_SQL="SELECT chunk_hash, bytes FROM mail_uploads WHERE account_id=? AND operation_id=? AND state='ready'";
export const MAIL_UPLOADS_MARK_DELETING_SQL="UPDATE mail_uploads SET state='deleting' WHERE account_id=? AND operation_id=?";
export const MAIL_UPLOADS_DELETING_SQL="SELECT chunk_hash FROM mail_uploads WHERE account_id=? AND operation_id=? AND state='deleting'";
export const MAIL_UPLOADS_DELETE_OPERATION_SQL="DELETE FROM mail_uploads WHERE account_id=? AND operation_id=? AND state='deleting'";
export const MAIL_UPLOADS_DELETE_CHUNK_SQL="DELETE FROM mail_uploads WHERE account_id=? AND operation_id=? AND chunk_hash=? AND state='deleting'";
const mailPartsConcurrency=deps=>clampConcurrency(deps.config?.mailPartsConcurrency,MAIL_PARTS_R2_CONCURRENCY);
const keyPrefix=async(account,operation)=>`mail-pending/${await sha256Hex(account)}/${operation}/`;
const key=async(account,operation,hash)=>`${await keyPrefix(account,operation)}${hash}`;

export async function uploadMailPart(deps,account,email,operation,hash,body) {
 if(typeof email!=='string'||email.length>320||!UUID.test(operation)||!SHA.test(hash))return 400;
 if(!await mailWriteLink(deps,account,email))return 403;
 const done=await deps.db.first("SELECT response_status FROM provider_operations WHERE account_id=? AND operation_id=? AND state='done'",account,operation);
 if(done?.response_status>=200&&done.response_status<300){await body?.cancel();return 204;}
 const reader=body?.getReader();if(!reader)return 400;
 const parts=[];let bytes=0;
 try {
  for(;;){const item=await reader.read();if(item.done)break;bytes+=item.value.length;
   if(bytes>CHUNK){await reader.cancel();return 413;}parts.push(item.value);}
 } finally {reader.releaseLock();}
 const now=deps.now(), args=[account,operation,hash];
 const inserted=await deps.db.run(`INSERT OR IGNORE INTO mail_uploads
 SELECT ?,?,?,?,'uploading',? WHERE COALESCE((SELECT SUM(bytes) FROM mail_uploads WHERE account_id=?),0)+?<=?`,
 ...args,bytes,now,account,bytes,QUOTA);
 const row=await deps.db.first('SELECT * FROM mail_uploads WHERE account_id=? AND operation_id=? AND chunk_hash=?',...args);
 if(!row)return 413;
 if(row.bytes!==bytes)return 409;
 if(row.state==='deleting')return 409;
 if(row.state==='ready' && await deps.blobs.head(await key(...args)))return 204;
 if(!inserted.changes) {
  const claimed=await deps.db.run(`UPDATE mail_uploads SET state='uploading',updated_at=?
   WHERE account_id=? AND operation_id=? AND chunk_hash=? AND (state='ready' OR (state='uploading' AND updated_at<?))`,now,...args,now-5*60*1000);
  if(!claimed.changes)return 409;
 }
 const object=await key(...args);
 const ok=await deps.blobs.put(object,new Blob(parts).stream(),{sha256:hash});
 if(!ok){await deps.db.run("UPDATE mail_uploads SET state='ready' WHERE account_id=? AND operation_id=? AND chunk_hash=?",...args);return 400;}
 const stillAuthorized=await mailWriteLink(deps,account,email);
 const finished=await deps.db.first("SELECT response_status FROM provider_operations WHERE account_id=? AND operation_id=? AND state='done'",account,operation);
 const current=await deps.db.first('SELECT state FROM mail_uploads WHERE account_id=? AND operation_id=? AND chunk_hash=?',...args);
 if(!stillAuthorized || !current || current.state==='deleting' || (finished?.response_status>=200&&finished.response_status<300)) {
  await deps.blobs.delete(object);
  await deps.db.run('DELETE FROM mail_uploads WHERE account_id=? AND operation_id=? AND chunk_hash=?',...args);
  return stillAuthorized ? (finished?.response_status>=200&&finished.response_status<300 ? 204 : 409) : 403;
 }
 await deps.db.run("UPDATE mail_uploads SET state='ready',updated_at=? WHERE account_id=? AND operation_id=? AND chunk_hash=?",deps.now(),...args);
 return 204;
}

export async function mailPartsReady(deps,account,operation,attachments) {
 if(!attachments.length)return true;
 const rows=await deps.db.all(MAIL_UPLOADS_READY_SQL,account,operation);
 const rowsByHash=new Map(rows.map(row=>[row.chunk_hash,row.bytes]));
 const uniqueHashes=new Set();
 for(const attachment of attachments) {
  let bytes=0;
  for(const hash of attachment.chunks) {
   const chunkBytes=rowsByHash.get(hash);
   if(chunkBytes===undefined)return false;
   bytes+=chunkBytes;
   uniqueHashes.add(hash);
  }
  if(bytes!==attachment.bytes)return false;
 }
 if(!uniqueHashes.size)return true;
 const prefix=await keyPrefix(account,operation);
 const mismatch=new Error('mail part mismatch');
 try {
  await runPool(uniqueHashes,mailPartsConcurrency(deps),async hash=>{
   const object=await deps.blobs.head(`${prefix}${hash}`);
   if(!object||object.size!==rowsByHash.get(hash))throw mismatch;
  });
 } catch(error) {
  if(error===mismatch)return false;
  throw error;
 }
 return true;
}

export async function* mailAttachment(deps,account,operation,attachment) {
 let bytes=0;
 for(const hash of attachment.chunks) {
  const object=await deps.blobs.get(await key(account,operation,hash));
  if(!object)throw new Error('mail attachment part unavailable');
  const reader=object.body.getReader();
  try {for(;;){const item=await reader.read();if(item.done)break;bytes+=item.value.length;
   if(bytes>attachment.bytes)throw new Error('mail attachment size changed');yield item.value;}}
  finally {await reader.cancel().catch(()=>{});reader.releaseLock();}
 }
 if(bytes!==attachment.bytes)throw new Error('mail attachment incomplete');
}

export async function removeMailParts(deps,account,operation) {
 const marked=await deps.db.run(MAIL_UPLOADS_MARK_DELETING_SQL,account,operation);
 if(!marked.changes)return;
 const rows=await deps.db.all(MAIL_UPLOADS_DELETING_SQL,account,operation);
 if(!rows.length)return;
 const prefix=await keyPrefix(account,operation);
 const deleted=[];
 let firstError=null;
 await runPool(rows,mailPartsConcurrency(deps),async row=>{
  try {
   await deps.blobs.delete(`${prefix}${row.chunk_hash}`);
   deleted.push(row.chunk_hash);
  } catch(error) {
   if(!firstError)firstError=error;
  }
 });
 if(!firstError) {
  await deps.db.run(MAIL_UPLOADS_DELETE_OPERATION_SQL,account,operation);
  return;
 }
 if(deleted.length) {
  await batchInChunks(deps.db,deleted.map(hash=>({sql:MAIL_UPLOADS_DELETE_CHUNK_SQL,params:[account,operation,hash]})));
 }
 throw firstError;
}

export async function sweepMailParts(deps) {
 const rows=await deps.db.all(`SELECT u.* FROM mail_uploads u WHERE u.updated_at<?
  AND NOT EXISTS(SELECT 1 FROM provider_operations p WHERE p.account_id=u.account_id AND p.operation_id=u.operation_id AND p.state<>'done')
  ORDER BY u.updated_at LIMIT 100`,deps.now()-DAY);
 if(!rows.length)return;
 const claimResults=await batchInChunks(
  deps.db,
  rows.map((row)=>({
   sql:`UPDATE mail_uploads SET state='deleting' WHERE account_id=? AND operation_id=? AND chunk_hash=? AND updated_at=?
    AND NOT EXISTS(SELECT 1 FROM provider_operations p WHERE p.account_id=? AND p.operation_id=? AND p.state<>'done')`,
   params:[row.account_id,row.operation_id,row.chunk_hash,row.updated_at,row.account_id,row.operation_id],
  })),
  DB_BATCH_CHUNK,
 );
 const claimed=rows.filter((_,index)=>claimResults[index]?.changes>0);
 if(!claimed.length)return;
 const keys=await Promise.all(claimed.map((row)=>key(row.account_id,row.operation_id,row.chunk_hash)));
 await deleteBlobs(deps.blobs,keys);
 await batchInChunks(
  deps.db,
  claimed.map((row)=>({
   sql:"DELETE FROM mail_uploads WHERE account_id=? AND operation_id=? AND chunk_hash=? AND state='deleting'",
   params:[row.account_id,row.operation_id,row.chunk_hash],
  })),
  DB_BATCH_CHUNK,
 );
}
