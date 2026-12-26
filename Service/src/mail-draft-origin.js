import {sha256Hex} from './crypto.js';
import {canonical,KEEP_DONE} from './provider-operation.js';

export const savedDraftSQL="UPDATE provider_operations SET request_cipher=?,resource_key=coalesce(?,resource_key) WHERE account_id=? AND operation_id=? AND state='done' AND response_status BETWEEN 200 AND 299";
export const draftReceiptSQL="SELECT response_cipher FROM provider_operations INDEXED BY provider_operations_item WHERE account_id=? AND resource_key=? AND google_sub=? AND queue='mail-draft' AND state='done' AND response_status BETWEEN 200 AND 299 AND updated_at>=? ORDER BY created_at DESC LIMIT 1";

export function draftResource(sub,id) {
 return sha256Hex(canonical({provider:'mail-draft',resource:[sub,id]}));
}

export async function overnightRevision(deps,vault,account,sub,draftID) {
 try {
  const row=await deps.db.first(draftReceiptSQL,account,await draftResource(sub,draftID),sub,deps.now()-KEEP_DONE);
  if(!row)return null;
  const receipt=JSON.parse(await vault.open('provider-operation:'+account,row.response_cipher));
  if(receipt.id!==draftID||receipt.overnight!==true)return null;
  const revision=receipt.message?.id;
  return typeof revision==='string'&&/^[a-zA-Z0-9_-]{1,200}$/.test(revision)?revision:null;
 }catch{return null;}
}
