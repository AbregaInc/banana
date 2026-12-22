import test from 'node:test';
import assert from 'node:assert/strict';
import {composeMail,parseMailComposition} from '../src/mail-compose.js';
const input=()=>({from:{address:'noor@plan.example',name:'Noor'},to:[{address:'reader@plan.example',name:'Reader'}],cc:[],bcc:[{address:'hidden@plan.example'}],subject:'Review café',plain:'Plain body',html:'<p>Rich body</p>',attachments:[]});
test('MIME preserves Unicode, reply identity, Bcc and alternative bodies',async()=>{
 const draft=parseMailComposition({...input(),inReplyTo:'<original@plan.example>',references:['<original@plan.example>']},'noor@plan.example');assert.ok(draft);
 const raw=await new Response(composeMail(draft,{messageID:'<stable@plan.example>',date:Date.UTC(2026,10,5),attachment:async function*(){}})).text();
 assert.match(raw,/Bcc: hidden@plan.example/);assert.match(raw,/Message-ID: <stable@plan.example>/);
 assert.match(raw,/In-Reply-To: <original@plan.example>/);assert.match(raw,/multipart\/alternative/);
 assert.match(raw,/text\/plain/);assert.match(raw,/text\/html/);assert.match(raw,/Subject: =\?UTF-8\?/i);
});
test('attachments stream through the MIME writer without file or URL access',async()=>{
 const data=Buffer.from([0,1,2,3,255]);const description=parseMailComposition({...input(),attachments:[{name:'fixture.bin',mimeType:'application/octet-stream',bytes:data.length,chunks:['a'.repeat(64)]}]},'noor@plan.example');
 let reads=0;
 const raw=await new Response(composeMail(description,{messageID:'<attachment@plan.example>',date:0,attachment:async function*(a){assert.equal(a.name,'fixture.bin');reads++;yield data;}})).text();
 assert.equal(reads,1);assert.match(raw,/Content-Disposition: attachment; filename=fixture.bin/);assert.ok(raw.includes(data.toString('base64')));
});
test('unsafe headers, sender substitution and malformed attachment references are refused',()=>{
 for(const change of [{subject:'subject\r\nBcc: attacker@plan.example'},{from:{address:'other@plan.example'}},{to:[{address:'reader@plan.example\nBcc:x@y'}]},
  {attachments:[{name:'x',mimeType:'text/plain',bytes:1,chunks:['https://foreign.example']}]}]) {
  assert.equal(parseMailComposition({...input(),...change},'noor@plan.example'),null);
 }
 const parsed=parseMailComposition({...input(),path:'/etc/passwd',headers:{Bcc:'attacker@plan.example'}},'noor@plan.example');assert.equal(parsed.path,undefined);assert.equal(parsed.headers,undefined);
});
test('Gmail draft validation rejects blocked suffixes and preserves ordinary attachment names',()=>{
 const parse=name=>parseMailComposition({...input(),attachments:[{name,mimeType:'application/octet-stream',bytes:0,chunks:[]}]},'noor@plan.example');
 for(const name of ['script.Js','report.pdf.EXE','installer.msixbundle','legacy.ex_','script.ps1. '])assert.equal(parse(name),null,name);
 for(const name of ['report.pdf','README','tax.zip','script.js.txt'])assert.ok(parse(name),name);
});
const reply=['BEGIN:VCALENDAR','PRODID:-//Banana//Banana//EN','VERSION:2.0','METHOD:REPLY','BEGIN:VEVENT','UID:call-1@plan.example',
 'SEQUENCE:0','DTSTAMP:20261214T192433Z','ORGANIZER:mailto:host@plan.example','ATTENDEE;PARTSTAT=ACCEPTED:mailto:noor@plan.example',
 'END:VEVENT','END:VCALENDAR'].join('\r\n')+'\r\n';
test('a calendar reply becomes an iMIP text/calendar REPLY part beside the readable body',async()=>{
 const draft=parseMailComposition({...input(),html:'',subject:'Accepted: Call',plain:'Noor Haddad has accepted this invitation.',
  calendar:{method:'REPLY',content:reply}},'noor@plan.example');
 assert.deepEqual(draft.calendar,{method:'REPLY',content:reply});
 const raw=await new Response(composeMail(draft,{messageID:'<reply@plan.example>',date:0,attachment:async function*(){}})).text();
 assert.match(raw,/Content-Type: text\/calendar; charset=utf-8; method=REPLY/);
 assert.match(raw,/Content-Type: application\/ics; name=invite\.ics/);
 assert.match(raw,/multipart\/alternative/);assert.doesNotMatch(raw,/text\/html/);
 const parts=raw.split(/\r\n--/).filter(p=>/method=REPLY/.test(p));
 assert.equal(parts.length,1);
 const [head,...body]=parts[0].split('\r\n\r\n');
 const encoded=body.join('\r\n\r\n').trim();
 const decoded=/base64/i.test(head)?Buffer.from(encoded.replace(/\s+/g,''),'base64').toString('utf8')
  :/quoted-printable/i.test(head)?encoded.replace(/=\r\n/g,'').replace(/=([0-9A-F]{2})/g,(_,h)=>String.fromCharCode(parseInt(h,16))):encoded;
 assert.equal(decoded.replace(/\r\n$/,''),reply.replace(/\r\n$/,''));
});
test('ordinary drafts carry no calendar part and malformed calendar replies are refused',async()=>{
 const plain=parseMailComposition(input(),'noor@plan.example');assert.equal(plain.calendar,undefined);
 const raw=await new Response(composeMail(plain,{messageID:'<plain@plan.example>',date:0,attachment:async function*(){}})).text();
 assert.doesNotMatch(raw,/text\/calendar/);
 for(const calendar of [{method:'REQUEST',content:reply},{method:'REPLY',content:reply.replace('METHOD:REPLY','METHOD:REQUEST')},
  {method:'REPLY',content:'BEGIN:VEVENT\r\nEND:VEVENT'},{method:'REPLY',content:reply+'METHOD:CANCEL\r\n'},
  {method:'REPLY',content:reply+'X'.repeat(65536)},{method:'REPLY'},'REPLY'])
  assert.equal(parseMailComposition({...input(),calendar},'noor@plan.example'),null,JSON.stringify(calendar).slice(0,60));
});
test('an imported draft keeps its Reply-To and inline pictures when Banana saves it again',async()=>{
 const data=Buffer.from([137,80,78,71]);
 const draft=parseMailComposition({...input(),html:'<p>Rich body</p><img src="cid:logo@plan.example">',replyTo:[{address:'desk@plan.example',name:'Front desk'}],
  attachments:[{name:'logo.png',mimeType:'image/png',bytes:data.length,chunks:['b'.repeat(64)],contentID:'logo@plan.example'}]},'noor@plan.example');
 assert.deepEqual(draft.replyTo,[{address:'desk@plan.example',name:'Front desk'}]);
 assert.equal(draft.attachments[0].contentID,'logo@plan.example');
 const raw=await new Response(composeMail(draft,{messageID:'<inline@plan.example>',date:0,attachment:async function*(){yield data;}})).text();
 assert.match(raw,/Reply-To: Front desk <desk@plan.example>/);
 assert.match(raw,/multipart\/related/);assert.match(raw,/Content-ID: <logo@plan.example>/);
});
test('drafts without Reply-To or inline pictures compose as before and malformed values are refused',async()=>{
 const plain=parseMailComposition({...input(),replyTo:[]},'noor@plan.example');
 assert.equal(plain.replyTo,undefined);
 const raw=await new Response(composeMail(plain,{messageID:'<plain@plan.example>',date:0,attachment:async function*(){}})).text();
 assert.doesNotMatch(raw,/Reply-To:/);assert.doesNotMatch(raw,/multipart\/related/);
 for(const change of [{replyTo:[{address:'desk@plan.example\nBcc:x@y'}]},{replyTo:'desk@plan.example'},
  {attachments:[{name:'logo.png',mimeType:'image/png',bytes:1,chunks:['b'.repeat(64)],contentID:'<logo>'}]},
  {attachments:[{name:'logo.png',mimeType:'image/png',bytes:1,chunks:['b'.repeat(64)],contentID:'a b'}]}])
  assert.equal(parseMailComposition({...input(),...change},'noor@plan.example'),null,JSON.stringify(change).slice(0,60));
});
