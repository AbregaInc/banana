import { chromium } from 'playwright-core';
import axe from 'axe-core';
import { mkdirSync,writeFileSync } from 'node:fs';
const base=process.argv[2] || 'http://127.0.0.1:8897';
const out=new URL(process.argv[3] || '../docs/blog/calendar-renderer/evidence/',import.meta.url);
mkdirSync(out,{recursive:true});
const browser=await chromium.launch({channel:process.env.BANANA_CHROMIUM_CHANNEL || 'chromium-headless-shell'});
const results=[];
try{
 for(const width of [375,768,1440]){
  const context=await browser.newContext({viewport:{width,height:1000},reducedMotion:'reduce'});
  for(const path of ['/','/email/','/calendar/','/local-ai/','/guides/how-busy-blocks-work/','/compare/','/compare/banana-vs-superhuman/','/compare/banana-vs-sunsama/','/blog/','/blog/optimizing-calendar-rendering-with-ai/','/about','/support','/privacy','/terms']){
   const page=await context.newPage(); const errors=[];
   page.on('pageerror',e=>errors.push(e.message));
   const response=await page.goto(base+path,{waitUntil:'networkidle'});
   await page.evaluate(async()=>{
    await document.fonts.ready;
    const images=[...document.images];
    images.forEach(img=>{if(img.loading==='lazy')img.loading='eager'});
    await Promise.allSettled(images.map(img=>img.decode()));
   });
   const check=await page.evaluate(()=>{
    const mainLinks=[...document.querySelectorAll('header.top nav[aria-label="Main"] a')];
    return {
     width:innerWidth,
     scrollWidth:document.documentElement.scrollWidth,
     h1:document.querySelectorAll('h1').length,
     main:document.querySelectorAll('main').length,
     images:[...document.images].filter(i=>!i.complete||!i.naturalWidth).map(i=>i.src),
     navTotal:mainLinks.length,
     navVisible:[...document.querySelectorAll('header nav a')].filter(a=>a.getClientRects().length).map(a=>a.textContent),
     navTargetsMet:mainLinks.every(a=>{const r=a.getBoundingClientRect();return r.width>=24&&r.height>=24;})
    };
   });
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
   const bookingLayout=path!=='/'||await page.locator('#booking-feature').evaluate(section=>{
    const illustration=section.querySelector('.booking-art').getBoundingClientRect();
    const copy=section.querySelector('.feature-copy').getBoundingClientRect();
    return section.querySelector('h2').textContent==='Scheduling built in'&&
     (matchMedia('(max-width:680px)').matches ? copy.bottom<=illustration.top : illustration.right<=copy.left);
   });
   const passed=response.status()===200&&check.scrollWidth<=width&&check.h1===1&&check.main===1&&!check.images.length&&!errors.length&&(!check.navTotal||(check.navVisible.length===check.navTotal&&(width>650||check.navTargetsMet)))&&scene&&calendarSync&&bookingLayout;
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
 const currentSlide=homepage.locator('.plan-slide[data-position="current"]');
 await homepage.locator('.plan-slide[data-position="current"][data-device="Mac"]').waitFor();
 const macShown=await currentSlide.locator('a').getAttribute('href')==='/assets/img/mac-plan.webp'&&
  await gallery.getByRole('button',{name:'Mac',exact:true}).getAttribute('aria-pressed')==='true';
 await gallery.getByRole('button',{name:'iPad',exact:true}).click();
 await homepage.locator('.plan-slide[data-position="current"][data-device="iPad"]').waitFor();
 const ipadShown=await currentSlide.locator('a').getAttribute('href')==='/assets/img/ipad-day.webp'&&
  await currentSlide.locator('img').getAttribute('height')==='1090';
 await homepage.getByRole('navigation',{name:'Features'}).getByRole('link',{name:'Booking',exact:true}).click();
 await homepage.getByText('✓ Booked at 11:00 AM',{exact:true}).waitFor();
 results.push({case:'homepage-story',passed:launchLayout&&manualMove&&chromeTitle&&hasSendPointer&&skipped&&macShown&&ipadShown&&
  homepage.url().endsWith('#booking-feature')&&
  await homepage.getByText('2 PM · 30-minute intro',{exact:true}).isVisible()});
 await homepage.close();
 for(const width of [320,390,1440]){
  const touch=width<500;
  const carouselPage=await browser.newPage({viewport:{width,height:900},hasTouch:touch,reducedMotion:touch?'reduce':'no-preference'});
  await carouselPage.goto(base.replace(/\/$/,'')+'/#screenshots');
  const carousel=carouselPage.getByRole('region',{name:'Calendar app screenshots'});
  const stage=carousel.locator('.plan-stage');
  const selected=carousel.locator('.plan-slide[data-position="current"]');
  async function shows(device){
   await stage.evaluate(el=>Promise.all(el.getAnimations({subtree:true}).map(animation=>animation.finished.catch(()=>{}))));
   return carousel.evaluate((el,device)=>{
    const stage=el.querySelector('.plan-stage').getBoundingClientRect();
    const current=el.querySelector('.plan-slide[data-position="current"]');
    const left=el.querySelector('.plan-slide[data-position="previous"]').getBoundingClientRect();
    const right=el.querySelector('.plan-slide[data-position="next"]').getBoundingClientRect();
    const center=current.getBoundingClientRect();
    const picker=el.querySelector('.plan-device-picker button[aria-pressed="true"]');
    const buttons=[...el.querySelectorAll('.plan-device-controls button')].map(button=>button.getBoundingClientRect());
    return current.dataset.device===device&&picker.dataset.device===device&&
     Math.abs((center.left+center.right-stage.left-stage.right)/2)<1&&
     left.left<stage.left&&left.right-stage.left>=18&&right.right>stage.right&&stage.right-right.left>=18&&
     center.left>=left.right&&center.right<=right.left&&
     buttons.every(button=>button.left>=stage.left&&button.right<=stage.right)&&
     [...el.querySelectorAll('.plan-slide[aria-hidden="true"] a')].every(link=>link.tabIndex===-1);
   },device);
  }
  let passed=true;
  for(const device of ['Mac','iPhone','iPad']){
   await carousel.getByRole('button',{name:'Next device'}).click();
   passed=await shows(device)&&passed;
  }
  const previous=carousel.getByRole('button',{name:'Previous device'});
  await previous.click();
  passed=await shows('iPhone')&&passed;
  await previous.press('ArrowLeft');
  passed=await shows('Mac')&&passed;
  await stage.scrollIntoViewIfNeeded();
  const bounds=await stage.boundingBox();
  if(touch){
   const cdp=await carouselPage.context().newCDPSession(carouselPage);
   const y=Math.round(bounds.y+bounds.height/2), x=Math.round(bounds.x+bounds.width/2);
   await cdp.send('Input.dispatchTouchEvent',{type:'touchStart',touchPoints:[{x,y}]});
   await cdp.send('Input.dispatchTouchEvent',{type:'touchMove',touchPoints:[{x:x-95,y}]});
   await cdp.send('Input.dispatchTouchEvent',{type:'touchEnd',touchPoints:[]});
  }else{
   await carouselPage.mouse.move(bounds.x+bounds.width/2,bounds.y+bounds.height/2);
   await carouselPage.mouse.wheel(80,0);
  }
  await carouselPage.waitForFunction(()=>document.querySelector('.plan-slide[data-position="current"]').dataset.device==='iPhone');
  passed=await shows('iPhone')&&passed;
  await carousel.getByRole('button',{name:'Previous device'}).click();
  passed=await shows('Mac')&&await selected.locator('a').getAttribute('href')==='/assets/img/mac-plan.webp'&&passed;
  results.push({case:'device-carousel',width,passed});
  await carouselPage.close();
 }
 const carouselUrl=base.replace(/\/$/,'')+'/#screenshots';
 const autoplayPage=await browser.newPage({viewport:{width:1440,height:900}});
 await autoplayPage.clock.install();
 await autoplayPage.goto(base);
 const autoplayStage=autoplayPage.locator('.plan-stage');
 const autoplaySlide=autoplayStage.locator('[data-position="current"]');
 await autoplayPage.clock.fastForward(11000);
 const holdsOffscreen=await autoplaySlide.getAttribute('data-device')==='iPad';
 await autoplayPage.locator('#screenshots').scrollIntoViewIfNeeded();
 await autoplayPage.getByRole('button',{name:'Stop carousel autoplay'}).waitFor();
 await autoplayPage.clock.fastForward(5100);
 await autoplayStage.locator('[data-position="current"][data-device="Mac"]').waitFor();
 await autoplayPage.clock.fastForward(5100);
 await autoplayStage.locator('[data-position="current"][data-device="iPhone"]').waitFor();
 await autoplayPage.getByRole('button',{name:'Next device'}).click();
 await autoplayStage.locator('[data-position="current"][data-device="iPad"]').waitFor();
 await autoplayPage.evaluate(()=>scrollTo(0,0));
 await autoplayPage.clock.fastForward(11000);
 await autoplayStage.scrollIntoViewIfNeeded();
 await autoplayPage.clock.fastForward(11000);
 results.push({case:'carousel-autoplay-stays-stopped',passed:holdsOffscreen&&
  await autoplaySlide.getAttribute('data-device')==='iPad'&&
  await autoplayPage.locator('#plan-stop').isHidden()});
 const queue=await autoplayStage.evaluate(el=>{
  const next=document.querySelector('[data-step="1"]');
  next.click();
  const motion=el.getAnimations({subtree:true});
  next.click();
  next.click();
  return motion.length===4&&motion.every(animation=>animation.playState==='running');
 });
 await autoplayStage.locator('[data-position="current"][data-device="iPad"]').waitFor();
 await autoplayStage.evaluate(el=>Promise.allSettled(el.getAnimations({subtree:true}).map(animation=>animation.finished)));
 results.push({case:'carousel-input-preserves-motion',passed:queue&&
  await autoplayStage.locator('.plan-buffer:not([data-position="parked"])').count()===0});
 await autoplayPage.close();

 const touchAutoplay=await browser.newPage({viewport:{width:390,height:900},hasTouch:true});
 await touchAutoplay.clock.install();
 await touchAutoplay.goto(carouselUrl);
 await touchAutoplay.getByRole('button',{name:'Stop carousel autoplay'}).waitFor();
 await touchAutoplay.clock.fastForward(5100);
 await touchAutoplay.locator('.plan-slide[data-position="current"][data-device="Mac"]').waitFor();
 await touchAutoplay.getByRole('button',{name:'Next device'}).tap();
 const touchSlide=touchAutoplay.locator('.plan-slide[data-position="current"][data-device="iPhone"]');
 await touchSlide.waitFor();
 await touchAutoplay.clock.fastForward(16000);
 results.push({case:'carousel-touch-stops-autoplay',passed:await touchSlide.count()===1&&
  await touchAutoplay.locator('#plan-stop').isHidden()});
 await touchAutoplay.close();

 const reducedCarousel=await browser.newPage({viewport:{width:390,height:900},reducedMotion:'reduce'});
 await reducedCarousel.clock.install();
 await reducedCarousel.goto(carouselUrl);
 await reducedCarousel.clock.fastForward(16000);
 results.push({case:'carousel-reduced-motion',passed:
  await reducedCarousel.locator('#plan-stop').isHidden()&&
  await reducedCarousel.locator('.plan-slide[data-position="current"]').getAttribute('data-device')==='iPad'});
 await reducedCarousel.close();
 for(const width of [320,650]){
  const narrow=await browser.newContext({viewport:{width,height:900},reducedMotion:'reduce'});
  for(const path of ['/blog/','/about','/guides/how-busy-blocks-work/','/compare/banana-vs-superhuman/','/support','/privacy','/terms']){
   const page=await narrow.newPage();
   const response=await page.goto(base+path,{waitUntil:'networkidle'});
   await page.evaluate(()=>document.fonts.ready);
   const navCheck=await page.evaluate(()=>{
    const links=[...document.querySelectorAll('header.top nav[aria-label="Main"] a')];
    const visible=links.filter(a=>a.getClientRects().length).map(a=>a.textContent);
    const targetsMet=links.every(a=>{const r=a.getBoundingClientRect();return r.width>=24&&r.height>=24;});
    return {scrollWidth:document.documentElement.scrollWidth,width:innerWidth,navTotal:links.length,navVisible:visible,targetsMet};
   });
   results.push({case:'editorial-mobile-nav',width,path,passed:response.status()===200&&navCheck.scrollWidth<=width&&navCheck.navTotal>0&&navCheck.navVisible.length===navCheck.navTotal&&navCheck.targetsMet,...navCheck});
   await page.close();
  }
  await narrow.close();
 }
 const compare=await browser.newPage({viewport:{width:320,height:850},reducedMotion:'reduce'});
 await compare.goto(base+'/compare/');
 const comparisons=await compare.locator('.compare-list a').evaluateAll(links=>links.map(link=>link.href));
 for(const url of comparisons){
  const reply=await compare.goto(url);
  const mobile=await compare.evaluate(()=>{
   const links=[...document.querySelectorAll('header.top nav[aria-label="Main"] a')];
   return {
    fits:document.documentElement.scrollWidth<=innerWidth,
    navTotal:links.length,
    navVisible:links.filter(a=>a.getClientRects().length).map(a=>a.textContent)
   };
  });
  results.push({case:'comparison-mobile',path:new URL(url).pathname,passed:reply.status()===200&&mobile.fits&&mobile.navTotal>0&&mobile.navVisible.length===mobile.navTotal&&
   await compare.getByRole('heading',{name:'Local AI in Banana'}).isVisible(),navVisible:mobile.navVisible});
 }
 await compare.close();
 const interactivePost=await browser.newPage({viewport:{width:1440,height:1000},reducedMotion:'reduce'});
 const interactiveResponse=await interactivePost.goto(base+'/blog/four-local-models-one-private-assistant/',{waitUntil:'networkidle'});
 const tablist=interactivePost.locator('[role="tablist"]');
 await tablist.waitFor();
 await interactivePost.addScriptTag({content:axe.source});
 const axeResult=await interactivePost.evaluate(()=>window.axe.run(document,{runOnly:{type:'rule',values:['color-contrast','aria-prohibited-attr']}}));
 const meterCheck=await interactivePost.locator('[role="meter"]').evaluateAll(meters=>
  meters.length===4&&meters.every(meter=>{
   const min=Number(meter.getAttribute('aria-valuemin'));
   const max=Number(meter.getAttribute('aria-valuemax'));
   const now=Number(meter.getAttribute('aria-valuenow'));
   return min===0&&max>0&&now>=min&&now<=max&&
    Boolean(meter.getAttribute('aria-valuetext'))&&Boolean(meter.getAttribute('aria-label'));
  }));
 const tabs=tablist.locator('[role="tab"]');
 const tabCount=await tabs.count();
 const firstTab=tabs.nth(0);
 const secondTab=tabs.nth(1);
 const lastTab=tabs.nth(tabCount-1);
 const panel=interactivePost.locator('[role="tabpanel"]');
 const panelId=await panel.getAttribute('id');
 const activeTab=tablist.locator('[role="tab"][aria-selected="true"]');
 const initialTabsValid=tabCount===6&&
  await activeTab.count()===1&&
  await activeTab.getAttribute('tabindex')==='0'&&
  await tablist.locator('[role="tab"][tabindex="-1"]').count()===5&&
  await panel.getAttribute('aria-labelledby')===await activeTab.getAttribute('id')&&
  await tabs.evaluateAll((els,id)=>els.every(el=>el.getAttribute('aria-controls')===id),panelId);
 await activeTab.focus();
 await interactivePost.keyboard.press('Home');
 const afterHome=await firstTab.evaluate(el=>document.activeElement===el)&&
  await firstTab.getAttribute('aria-selected')==='true'&&
  await firstTab.getAttribute('tabindex')==='0'&&
  await panel.getAttribute('aria-labelledby')===await firstTab.getAttribute('id');
 await interactivePost.keyboard.press('ArrowRight');
 const afterArrowRight=await secondTab.evaluate(el=>document.activeElement===el)&&
  await secondTab.getAttribute('aria-selected')==='true'&&
  await secondTab.getAttribute('tabindex')==='0'&&
  await firstTab.getAttribute('tabindex')==='-1'&&
  await panel.getAttribute('aria-labelledby')===await secondTab.getAttribute('id');
 await interactivePost.keyboard.press('End');
 const afterEnd=await lastTab.evaluate(el=>document.activeElement===el)&&
  await lastTab.getAttribute('aria-selected')==='true';
 await interactivePost.keyboard.press('ArrowRight');
 const afterWrapRight=await firstTab.evaluate(el=>document.activeElement===el)&&
  await firstTab.getAttribute('aria-selected')==='true';
 await interactivePost.keyboard.press('ArrowLeft');
 const afterWrapLeft=await lastTab.evaluate(el=>document.activeElement===el)&&
  await lastTab.getAttribute('aria-selected')==='true';
 results.push({
  case:'interactive-post-accessibility',
  path:'/blog/four-local-models-one-private-assistant/',
  passed:interactiveResponse.status()===200&&axeResult.violations.length===0&&meterCheck&&
   initialTabsValid&&afterArrowRight&&afterEnd&&afterWrapRight&&afterWrapLeft&&afterHome,
  axeViolations:axeResult.violations.map(v=>({id:v.id,count:v.nodes.length})),
  meterCheck,
  initialTabsValid,
  afterArrowRight,
  afterEnd,
  afterWrapRight,
  afterWrapLeft,
  afterHome
 });
 await interactivePost.close();
 const settleFocus=page=>page.evaluate(async()=>{
  const transitions=document.activeElement.getAnimations().filter(animation=>animation instanceof CSSTransition);
  await Promise.allSettled(transitions.map(transition=>transition.finished));
 });
 const subviewBase=base.replace(/\/$/,'')+'/blog/four-local-models-one-private-assistant/';
 const paperPage=await browser.newPage({viewport:{width:1440,height:900},reducedMotion:'reduce'});
 const paperErrors=[];
 paperPage.on('pageerror',e=>paperErrors.push(e.message));
 const paperResponse=await paperPage.goto(subviewBase+'?view=paper',{waitUntil:'networkidle'});
 await paperPage.locator('#fig-5 select').first().waitFor();
 await paperPage.locator('#fig-5 select').first().focus();
 await paperPage.keyboard.press('Tab');
 await settleFocus(paperPage);
 const paneBefore=await paperPage.evaluate(()=>{
  const pane=document.activeElement;
  const style=getComputedStyle(pane);
  return {isPane:pane?.classList.contains('paper-transcript-scroll')??false,role:pane?.getAttribute('role'),label:pane?.getAttribute('aria-label')??'',outlineStyle:style.outlineStyle,outlineWidth:parseFloat(style.outlineWidth)||0,outlineColor:style.outlineColor,scrollTop:pane?.scrollTop??0,scrollHeight:pane?.scrollHeight??0,clientHeight:pane?.clientHeight??0,windowY:window.scrollY};
 });
 await paperPage.keyboard.press('ArrowDown');
 await paperPage.keyboard.press('PageDown');
 await paperPage.waitForFunction(before=>(document.activeElement?.scrollTop??0)>before,paneBefore.scrollTop,{timeout:2000}).catch(()=>{});
 const paneAfter=await paperPage.evaluate(()=>({scrollTop:document.activeElement?.scrollTop??0,windowY:window.scrollY}));
 await paperPage.addScriptTag({content:axe.source});
 const paperAxe=await paperPage.evaluate(async()=>{
  const report=await window.axe.run(document,{runOnly:{type:'rule',values:['select-name','scrollable-region-focusable']}});
  return {violations:report.violations.map(v=>({id:v.id,nodes:v.nodes.length})),selects:document.querySelectorAll('#fig-5 select').length,panes:document.querySelectorAll('#fig-5 .paper-transcript-scroll').length,mains:document.querySelectorAll('#main').length};
 });
 results.push({case:'paper-subview-a11y',passed:paperResponse.status()===200&&!paperErrors.length&&paperAxe.violations.length===0&&paperAxe.selects===2&&paperAxe.panes===2&&paperAxe.mains===1&&paneBefore.isPane&&paneBefore.role==='region'&&paneBefore.label.length>0&&paneBefore.outlineStyle!=='none'&&paneBefore.outlineWidth>=2&&paneBefore.outlineColor==='rgb(34, 29, 56)'&&paneBefore.scrollHeight>paneBefore.clientHeight&&paneAfter.scrollTop>paneBefore.scrollTop&&paneAfter.windowY===paneBefore.windowY,violations:paperAxe.violations,paneBefore,paneAfter,errors:paperErrors});
 await paperPage.close();
 const playgroundPage=await browser.newPage({viewport:{width:1440,height:900},reducedMotion:'reduce'});
 const playgroundErrors=[];
 playgroundPage.on('pageerror',e=>playgroundErrors.push(e.message));
 const playgroundResponse=await playgroundPage.goto(subviewBase+'?view=playground',{waitUntil:'networkidle'});
 await playgroundPage.locator('#playground-prompt').waitFor();
 await playgroundPage.keyboard.press('Tab');
 const skipFocused=await playgroundPage.evaluate(()=>document.activeElement?.classList.contains('skip')??false);
 await playgroundPage.keyboard.press('Enter');
 const mainCheck=await playgroundPage.evaluate(()=>({mains:document.querySelectorAll('#main').length,tag:document.getElementById('main')?.tagName,activeId:document.activeElement?.id}));
 await playgroundPage.locator('section button[aria-pressed]').last().focus();
 await playgroundPage.keyboard.press('Tab');
 await settleFocus(playgroundPage);
 const promptFocus=await playgroundPage.evaluate(()=>{
  const el=document.activeElement;
  const style=getComputedStyle(el);
  return {id:el?.id,outlineStyle:style.outlineStyle,outlineWidth:parseFloat(style.outlineWidth)||0,outlineColor:style.outlineColor};
 });
 results.push({case:'playground-subview-a11y',passed:playgroundResponse.status()===200&&!playgroundErrors.length&&skipFocused&&mainCheck.mains===1&&mainCheck.tag==='MAIN'&&mainCheck.activeId==='main'&&promptFocus.id==='playground-prompt'&&promptFocus.outlineStyle!=='none'&&promptFocus.outlineWidth>=2&&promptFocus.outlineColor==='rgb(34, 29, 56)',skipFocused,mainCheck,promptFocus,errors:playgroundErrors});
 await playgroundPage.close();
 writeFileSync(new URL('layout.json',out),JSON.stringify(results,null,2)+'\n');
 console.log(JSON.stringify({checks:results.length,failures:results.filter(r=>!r.passed)},null,2));
 if(results.some(r=>!r.passed))process.exitCode=1;
}finally{await browser.close()}
