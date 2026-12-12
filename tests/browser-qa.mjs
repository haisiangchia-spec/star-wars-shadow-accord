import { chromium } from 'playwright';
import { readFile, mkdir, writeFile } from 'node:fs/promises';
import { createHash } from 'node:crypto';
import assert from 'node:assert/strict';
const source = await readFile('cloud.html','utf8');
const hash = s => createHash('sha256').update(s).digest('hex');
const live = process.env.QA_LIVE_URL;
let html = source;
await mkdir('qa-results',{recursive:true});
if(live){
  let matched=false;
  for(let i=0;i<12;i++){
    const u=new URL(live);u.searchParams.set('qa',String(Date.now()));
    try{
      const response=await fetch(u,{cache:'no-store',signal:AbortSignal.timeout(15000)});
      const body=await response.text();
      console.log('Published HTTP status',response.status,'SHA256',hash(body),'expected',hash(source));
      if(response.ok && hash(body)===hash(source)){html=body;matched=true;break}
    }catch(e){console.log('Publication check:',e.message)}
    if(i<11)await new Promise(r=>setTimeout(r,15000));
  }
  assert(matched,'Published cloud.html does not match checkout; deployment not verified');
}
const gmStart=html.indexOf('async function gm(){');
const sceneStart=html.indexOf('async function display(){',gmStart);
const sceneEnd=html.indexOf('await episodeStoryGuide(draft,ep,sceneIndex,go);',sceneStart);
assert(gmStart>=0&&sceneStart>gmStart&&sceneEnd>sceneStart,'Scene harness anchors changed');
const scene=html.slice(sceneStart,sceneEnd)+'scenes.replaceChildren(draft)}';
const startup='const inviteToken=new URLSearchParams(location.hash.slice(1)).get(\'invite\');if(inviteToken)invitationRegistration(inviteToken);else login();';
assert(html.includes(startup),'Startup anchor changed');
const fixture=`
db={from(t){return {select(){return this},eq(){return Promise.resolve({data:[{campaign_id:'fixture-campaign',role:'gm'}]})},in(){return Promise.resolve({data:[{id:'fixture-campaign',title:'The Last Directive'}]})}}}};
user={id:'fixture-gm'};
gm=async function(){
pack={episodes:[{id:'E01',title:"Dead Man's Cargo",scenes:[{title:'Adelphi briefing'},{title:'Karthos arrival'}]}]};
const guide=S('Episode guide'),sel=dropdown(guide,'Episode',['E01']),scenes=E('div');guide.append(scenes);
let sceneIndex=0,renderVersion=0;
${scene}
await display();
};
await choose();
`;
html=html.replace(startup,()=>fixture);
const browser=await chromium.launch({headless:true});
const results=[];
try{
 for(const width of [320,375,390,768,1280]){
   const page=await browser.newPage({viewport:{width,height:900}});
   const base=live||'https://qa.invalid/cloud.html';
   const errors=[];
   page.on('pageerror',e=>errors.push(e.message));
   await page.route('**/*',async route=>{
     const u=new URL(route.request().url());
     if(u.href===base){return route.fulfill({contentType:'text/html',body:html})}
     if(u.pathname.endsWith('/rules.mjs')||u.pathname.endsWith('/concepts.mjs')){
       return route.fulfill({contentType:'text/javascript',body:await readFile(u.pathname.split('/').pop(),'utf8')});
     }
     if(u.hostname==='cdn.jsdelivr.net'&&u.pathname.includes('supabase-js')){
       return route.fulfill({contentType:'text/javascript',headers:{'Access-Control-Allow-Origin':'*'},body:'export function createClient(){throw new Error("QA must not use real authentication")}'});
     }
     return route.abort();
   });
   await page.goto(base);
   const card=page.locator('.campaign-choice');
   await card.waitFor({state:'visible'});
   assert.equal(await card.locator('.campaign-choice-title').innerText(),'The Last Directive');
   assert.equal(await card.locator('.campaign-choice-role').innerText(),'Game Master');
   assert(!(await card.innerText()).includes('fixture-campaign'));
   const prefix=(live?'published':'local')+'-'+width;
   await page.screenshot({path:'qa-results/'+prefix+'-selector.png',fullPage:true});
   await card.click();
   await page.locator('.scene-nav select').waitFor({state:'visible'});
   const m=await page.evaluate(()=>{
     const rect=el=>{const r=el.getBoundingClientRect();return {top:r.top,bottom:r.bottom,height:r.height,left:r.left,right:r.right}};
     return {buttons:[...document.querySelectorAll('.console-controls>button')].map(rect),scene:[...document.querySelectorAll('.scene-nav>button,.scene-nav select')].map(rect),overflow:document.documentElement.scrollWidth>innerWidth};
   });
   await page.screenshot({path:'qa-results/'+prefix+'-console.png',fullPage:true});
   assert.equal(m.buttons.length,2);
   assert.equal(m.scene.length,3);
   assert(Math.abs(m.buttons[0].top-m.buttons[1].top)<1,'Console button tops differ');
   assert(Math.abs(m.buttons[0].height-m.buttons[1].height)<1,'Console button heights differ');
   for(const r of m.scene)assert(Math.abs(r.bottom-m.scene[0].bottom)<1,'Scene controls misaligned');
   assert(!m.overflow,'Horizontal page overflow');
   assert.deepEqual(errors,[]);
   await page.locator('.scene-nav>button').last().click();
   assert.equal(await page.locator('.scene-nav select').inputValue(),'1');
   results.push({width,...m});
   await page.close();
 }
}finally{
 await writeFile('qa-results/'+(live?'published':'local')+'-measurements.json',JSON.stringify(results,null,2));
 await browser.close();
}
console.log('Browser QA passed:',results.length,'viewports. Fixture-based; not live authentication.');
