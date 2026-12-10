import { chromium } from 'playwright-core';
import { mkdirSync,writeFileSync } from 'node:fs';
const base=process.argv[2] || 'http://127.0.0.1:8897';
const out=new URL(process.argv[3] || '../docs/blog/calendar-renderer/evidence/',import.meta.url);
mkdirSync(out,{recursive:true});
const browser=await chromium.launch({channel:process.env.BANANA_CHROMIUM_CHANNEL || 'chromium-headless-shell'});
const results=[];
try{
 for(const width of [375,768,1440]){
  const context=await browser.newContext({viewport:{width,height:1000},reducedMotion:'reduce'});
  for(const path of ['/','/email/','/calendar/','/local-ai/','/compare/','/compare/banana-vs-superhuman/','/compare/banana-vs-sunsama/','/blog/','/blog/optimizing-calendar-rendering-with-ai/','/about','/support','/privacy','/terms']){
   const page=await context.newPage(); const errors=[];
   page.on('pageerror',e=>errors.push(e.message));
   const response=await page.goto(base+path,{waitUntil:'networkidle'});
   await page.evaluate(async()=>{
    await document.fonts.ready;
    const images=[...document.images];
    images.forEach(img=>{if(img.loading==='lazy')img.loading='eager'});
    await Promise.allSettled(images.map(img=>img.decode()));
   });
   const check=await page.evaluate(()=>({width:innerWidth,scrollWidth:document.documentElement.scrollWidth,h1:document.querySelectorAll('h1').length,main:document.querySelectorAll('main').length,images:[...document.images].filter(i=>!i.complete||!i.naturalWidth).map(i=>i.src),navVisible:[...document.querySelectorAll('header nav a')].filter(a=>a.getClientRects().length).map(a=>a.textContent)}));
   const scene=path!=='/'||await page.evaluate(()=>{
    const chrome=document.querySelector('.scene > .app-chrome');
    const email=document.querySelector('.scene > .panel-mail').getBoundingClientRect();
    const calendar=document.querySelector('.scene > .panel-calendar').getBoundingClientRect();
    const requestCard=document.querySelector('.thread-message.request');
    const request=getComputedStyle(requestCard);
    const replyCard=document.querySelector('.thread-message.reply');
    const reply=getComputedStyle(replyCard);
    const lanes=document.querySelector('.calendar .lanes').getBoundingClientRect();
    const aligned=innerWidth<=680 ? Math.abs(email.bottom-calendar.top)<1
     : Math.abs(email.right-calendar.left)<1&&Math.abs(email.top-calendar.top)<1&&
       Math.abs(requestCard.getBoundingClientRect().top-lanes.top)<1&&Math.abs(replyCard.getBoundingClientRect().bottom-lanes.bottom)<1;
    return chrome.getBoundingClientRect().height>0&&chrome.textContent.trim()==='Banana'&&aligned&&
     ['border','borderRadius','padding','backgroundColor'].every(property=>request[property]===reply[property]);
   });
   const calendarSync=path!=='/'||await page.locator('.busy-pair tbody tr').evaluateAll(rows=>
    rows.length===2&&rows.every((row,index)=>{
     const cells=[...row.cells];
     const blockerColumn=1-index;
     const times=cells.map(cell=>cell.querySelector('.busy-time')?.textContent);
     const labels=cells.map(cell=>cell.querySelector('strong')?.textContent);
     return cells.length===2&&times[0]&&times[0]===times[1]&&
      labels.every((label,column)=>label&&(label==='Busy')===(column===blockerColumn));
    }));
   const passed=response.status()===200&&check.scrollWidth<=width&&check.h1===1&&check.main===1&&!check.images.length&&!errors.length&&scene&&calendarSync;
   results.push({width,path,status:response.status(),passed,...check,errors});
   if(['/blog/','/blog/optimizing-calendar-rendering-with-ai/'].includes(path)&&(width===375||width===1440))await page.screenshot({path:new URL(`blog${path==='/blog/'?'-index':'-article'}-${width}.png`,out).pathname,fullPage:true});
   if(path==='/blog/'){
    const article='/blog/optimizing-calendar-rendering-with-ai/';
    await page.locator(`.post-row h2 a[href="${article}"]`).click();
    await page.waitForURL(url=>url.pathname===article);
   }
   await page.close();
  }
  await context.close();
 }
 const context=await browser.newContext({javaScriptEnabled:false,viewport:{width:375,height:900}});
 const page=await context.newPage();await page.goto(base+'/blog/optimizing-calendar-rendering-with-ai/');
 results.push({case:'blog-no-javascript',passed:await page.getByRole('heading',{level:1,name:'From 15 ms to 2.3 ms in our calendar renderer'}).isVisible()});
 await page.goto(base);
 results.push({case:'homepage-no-javascript',passed:
  await page.getByText('Reply sent',{exact:true}).isVisible() &&
  await page.getByText('✓ Booked at 11:00 AM',{exact:true}).isVisible() &&
  !await page.getByRole('button',{name:'Replay'}).isVisible()});
 await context.close();
 const homepage=await browser.newPage({viewport:{width:390,height:900}});
 await homepage.goto(base);
 const launchLayout=await homepage.evaluate(()=>{
  const buttons=document.querySelector('.intro .download-actions');
  const beta=document.querySelector('.intro .beta-link');
  return beta.getBoundingClientRect().top>=buttons.getBoundingClientRect().bottom&&
   getComputedStyle(beta).fontSize==='12px';
 });
 const scene=homepage.locator('.scene');
 await scene.getByText('Drafted by Banana',{exact:true}).waitFor();
 await homepage.waitForFunction(()=>document.querySelector('.scene').dataset.stage==='moving');
 const manualMove=(await homepage.locator('#status').textContent())==='You move Design review on Work to 2 PM.';
 const chromeTitle=(await scene.locator('.app-chrome').textContent()).trim()==='Banana';
 await homepage.waitForFunction(()=>{
  const offset=name=>new DOMMatrixReadOnly(getComputedStyle(document.querySelector('.'+name+' .block')).transform).m41;
  return offset('work')>0&&offset('personal')===0&&offset('studio')===0;
 });
 const hasSendPointer=await scene.locator('.send-cursor').count()===1;
 await homepage.waitForFunction(()=>document.querySelector('.scene').dataset.stage==='synced');
 await homepage.getByRole('button',{name:'Replay',exact:true}).click();
 await homepage.getByRole('button',{name:'Skip animation',exact:true}).click();
 const skipped=await scene.getAttribute('data-stage')==='synced';
 const gallery=homepage.getByRole('group',{name:'Calendar screenshot device'});
 await gallery.getByRole('button',{name:'Mac',exact:true}).click();
 const macShown=await homepage.locator('#plan-shot').getAttribute('src')==='/assets/img/mac-plan.webp'&&
  await homepage.locator('#plan-shot-full-size').getAttribute('href')==='/assets/img/mac-plan.webp'&&
  await gallery.getByRole('button',{name:'Mac',exact:true}).getAttribute('aria-pressed')==='true';
 await gallery.getByRole('button',{name:'iPad',exact:true}).click();
 const ipadShown=await homepage.locator('#plan-shot-link').getAttribute('href')==='/assets/img/ipad-day.webp'&&
  await homepage.locator('#plan-shot-full-size').getAttribute('href')==='/assets/img/ipad-day.webp'&&
  await homepage.locator('#plan-shot').getAttribute('height')==='1090';
 await homepage.getByRole('navigation',{name:'Features'}).getByRole('link',{name:'Booking',exact:true}).click();
 await homepage.getByText('✓ Booked at 11:00 AM',{exact:true}).waitFor();
 results.push({case:'homepage-story',passed:launchLayout&&manualMove&&chromeTitle&&hasSendPointer&&skipped&&macShown&&ipadShown&&
  homepage.url().endsWith('#booking-feature')&&
  await homepage.getByText('2 PM · 30-minute intro',{exact:true}).isVisible()});
 await homepage.close();
 const compare=await browser.newPage({viewport:{width:320,height:850},reducedMotion:'reduce'});
 await compare.goto(base+'/compare/');
 const comparisons=await compare.locator('.compare-list a').evaluateAll(links=>links.map(link=>link.href));
 for(const url of comparisons){
  const reply=await compare.goto(url);
  const fits=await compare.evaluate(()=>document.documentElement.scrollWidth<=innerWidth);
  results.push({case:'comparison-mobile',path:new URL(url).pathname,passed:reply.status()===200&&fits&&
   await compare.getByRole('heading',{name:'Local AI in Banana'}).isVisible()});
 }
 await compare.close();
 writeFileSync(new URL('layout.json',out),JSON.stringify(results,null,2)+'\n');
 console.log(JSON.stringify({checks:results.length,failures:results.filter(r=>!r.passed)},null,2));
 if(results.some(r=>!r.passed))process.exitCode=1;
}finally{await browser.close()}
