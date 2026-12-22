export const MAIL_READ_UNITS_PER_MINUTE = 5000;
export function mailReadUnits(request) {
 const format=request.query.find(x=>x.name==='format')?.value ?? 'full';
 switch(request.resource) {
 case 'profile': case 'labels': case 'sendAs': return 1;
 case 'history': return 2;
 case 'messages': case 'drafts': return 5;
 case 'attachment': return 20;
 case 'message': case 'draft': return ['full','raw','html'].includes(format)?60:20;
 case 'thread': return format==='full'?120:40;
 case 'modify': case 'createLabel': return 5;
 default: throw new Error('unsupported mail read');
 }
}
export async function reserveMailRead(deps,sub,request,{maxWait=10_000}={}) {
 const now=deps.now(), interval=Math.ceil(mailReadUnits(request)*60_000/MAIL_READ_UNITS_PER_MINUTE);
 const row=await deps.db.first(`INSERT INTO mail_read_pacing(google_sub,next_at) VALUES(?,?)
 ON CONFLICT(google_sub) DO UPDATE SET next_at=MAX(mail_read_pacing.next_at,?)+?
 WHERE mail_read_pacing.next_at<=?
 RETURNING next_at`,sub,now+interval,now,interval,now+maxWait);
 return row?{waitMS:Math.max(0,row.next_at-interval-now)}:null;
}
export async function nextMailReadAt(deps,sub) {
 const row=await deps.db.first('SELECT next_at FROM mail_read_pacing WHERE google_sub=?',sub);
 return Math.max(deps.now(),Number(row?.next_at??0));
}
