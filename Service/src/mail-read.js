import {reserveMailRead} from './mail-read-pacing.js';
import {mailLink} from './mail-grant.js';
import {featureAllowed,googleCapabilities} from './feature-access.js';
import {GoogleRefused} from './google.js';
import {mailboxRead} from './mail-sync.js';
import {overnightRevision} from './mail-draft-origin.js';
const id=x=>typeof x==='string'&&x.length>0&&x.length<=2048&&!['.','..'].includes(x)&&!/[\x00-\x1f]/.test(x);
const rules={drafts:['q','includeSpamTrash','pageToken','maxResults'],draft:['format'],profile:[],labels:[],sendAs:[],messages:['labelIds','q','includeSpamTrash','pageToken','maxResults'],
 history:['startHistoryId','pageToken','maxResults'],message:['format','metadataHeaders'],thread:['format','metadataHeaders'],attachment:[]};
export function parseMailRead(x) {
 if(!x||!Object.hasOwn(rules,x.resource)||!id(x.email)||!Array.isArray(x.query)||x.query.length>40)return null;
 const needsID=['draft','message','thread','attachment'].includes(x.resource);
 if(needsID?!id(x.id):x.id!=null)return null;
 if(x.resource==='attachment'?!id(x.attachmentID):x.attachmentID!=null)return null;
 const seen=new Set();
 for(const q of x.query) {
  if(!q||!rules[x.resource].includes(q.name)||typeof q.value!=='string'||q.value.length>16384)return null;
  if(seen.has(q.name)&&!['labelIds','metadataHeaders'].includes(q.name))return null;seen.add(q.name);
  if(q.name==='maxResults'&&(!/^\d+$/.test(q.value)||+q.value<1||+q.value>500))return null;
  if(q.name==='format'&&!['minimal','metadata','full','raw'].includes(q.value))return null;
  if(q.name==='startHistoryId'&&!/^\d+$/.test(q.value))return null;
 }
 return {email:x.email.toLowerCase(),resource:x.resource,id:x.id??null,attachmentID:x.attachmentID??null,
  query:x.query.map(({name,value})=>({name,value}))};
}
export async function mailRead(deps,vault,account,request,includeDraftOrigin=false) {
 const fail=(status,message)=>({status,body:{error:{code:status,message}}});
 if(!await featureAllowed(deps,account,'email'))return fail(403,'Email access is unavailable.');
 const link=await mailLink(deps,account,request.email);
 if(!link||!googleCapabilities({...link,has_token:Boolean(link.refresh_token)}).mailModify)return fail(403,'Connect this Google account.');
 try {
  const served=await mailboxRead(deps,vault,link,request);
  if(served)return served;
  const reservation=await reserveMailRead(deps,link.sub,request);
  if(!reservation)return {...fail(429,'Mail reads are queued. Retry shortly.'),retryAfter:1};
  if(reservation.waitMS>0) {
   await deps.sleep(reservation.waitMS);
   const current=await mailLink(deps,account,request.email);
   if(!await featureAllowed(deps,account,'email')||!current||current.refresh_token!==link.refresh_token||
      !googleCapabilities({...current,has_token:Boolean(current.refresh_token)}).mailModify)return fail(403,'Email access changed.');
  }
  const {accessToken}=await deps.google.refresh(await vault.open(link.sub,link.refresh_token));
  const answer=await deps.google.mailRead(accessToken,request);
  if(includeDraftOrigin&&request.resource==='draft'&&request.query.some(q=>q.name==='format'&&q.value==='full')&&answer.status===200) {
   const revision=await overnightRevision(deps,vault,account,link.sub,request.id);
   if(revision)return {...answer,overnightRevision:revision};
  }
  return answer;
 } catch(error) {
  if(!(error instanceof GoogleRefused))console.log(`mail read failed: ${request.resource} ${error?.name??'Error'} ${error?.status??''}`.trim());
  return fail(error instanceof GoogleRefused?403:502,error instanceof GoogleRefused?'Reconnect this Google account.':'Email temporarily unavailable.');
 }
}
