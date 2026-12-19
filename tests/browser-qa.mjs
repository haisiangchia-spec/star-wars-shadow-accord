import { chromium } from 'playwright';
import { readFile, mkdir, writeFile } from 'node:fs/promises';
import { createHash } from 'node:crypto';
import assert from 'node:assert/strict';
// Check venture progress independently of the broader Adventure fixture.
await import('./venture-manual-progress.mjs');
const source = await readFile('cloud.html','utf8');
const hash = s => createHash('sha256').update(s).digest('hex');
// Every app module import must use the current Git blob hash, including when an old
// mobile browser has cached the unversioned module from an earlier deployment.
for(const m of source.matchAll(/from '\.\/([^'?]+\.mjs)(?:\?v=([^']+))?';/g)){
 const bytes=await readFile(m[1]);
 const version=createHash('sha1').update('blob '+bytes.length+'\0').update(bytes).digest('hex').slice(0,12);
 assert.equal(m[2],version,'Refresh the import version for '+m[1]+' using node tests/version-cloud-modules.mjs');
}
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
const sceneEnd=html.indexOf('await episodeStoryGuide(draft,ep,sceneIndex,go,nav);',sceneStart);
assert(gmStart>=0&&sceneStart>gmStart&&sceneEnd>sceneStart,'Scene harness anchors changed');
const scene=html.slice(sceneStart,sceneEnd)+'await episodeStoryGuide(draft,ep,sceneIndex,go,nav);scenes.replaceChildren(draft)}';
const startup='const inviteToken=new URLSearchParams(location.hash.slice(1)).get(\'invite\');if(inviteToken)invitationRegistration(inviteToken);else restoreLogin();';
assert(html.includes(startup),'Startup anchor changed');
const fixture=`
const records=new Map(),shared=new Map();
records.set('strategy-state',{day:0,clocks:{FC01:{ticks:2,size:8,active:true}},ratings:{GS01:2}});
const qaSheets=[{id:'PC01',body:{name:'The Veteran'},owner_id:'user-1'},{id:'PC02',body:{name:'The Defector'},owner_id:'user-2'}];
const qaKnown=[{id:'event-1',sheet_id:'PC01',title:'Veteran private lead',description:'A private veteran observation.',kind:'note',day:0,document_style:'plain'},{id:'event-1',sheet_id:'PC02',title:'Defector private lead',description:'A private defector observation.',kind:'note',day:0,document_style:'D05'}];
records.set('note:E01-S01','SECRET legacy personal note');
const qaReadCalls=[],qaLoaded=[];
window.qaReadCalls=()=>qaReadCalls.slice();window.qaLoaded=()=>qaLoaded.slice();
put=async(t,id,body)=>{
 const previous=records.get(id);(t==='reveals'?shared:records).set(id,structuredClone(body));
 if(t==='gm_records'&&id.startsWith('clock:')&&body.shiftNonce&&body.shiftNonce!==previous?.shiftNonce){const k='tracker-shifts:scene:'+id.slice(6),before=previous?.ticks??previous?.retainedTicks??0,after=body.ticks??body.retainedTicks??before;records.set(k,[...(records.get(k)||[]),{reference:body.shiftReference,reason:body.shiftReason,delta:after-before,before,after}])}
 if(t==='gm_records'&&(id.startsWith('tracker-config:')||id.startsWith('clock:'))){
  const key=id.startsWith('tracker-config:')?id.slice(15):'scene:'+id.slice(6),cfg=records.get('tracker-config:'+key);if(!cfg)return;
  const old=records.get('tracker-state:'+key)||{fired:{},value:null},source=key.startsWith('scene:')?records.get('clock:'+key.slice(6)):key.startsWith('campaign:')?records.get('strategy-state').clocks[key.slice(9)]:{ticks:0};
  const value=source?.ticks??null,active=value!==null,fired={...old.fired};
  for(const r of cfg.rules){if(active&&r.direction==='up'&&value>=r.at&&(old.value===null||old.value<r.at)&&!fired[r.id])fired[r.id]=1}
  records.set('tracker-state:'+key,{value,active,fired});if(cfg.published)shared.set('tracker:'+key,{kind:'tracker',title:cfg.title,text:cfg.description,min:cfg.min,max:cfg.max,value,active,shifts:records.get('tracker-shifts:'+key)||[],consequences:cfg.rules.filter(r=>r.share&&fired[r.id]).map(r=>({id:r.id,text:r.text,count:fired[r.id]}))});else shared.delete('tracker:'+key)
 }
};
removeReveal=async id=>shared.delete(id);
window.qaBusy=()=>busy;
window.qaOpenModule=()=>openEpisodeModule(pack.episodes[0]);
window.qaRecords=()=>({private:Object.fromEntries(records),shared:Object.fromEntries(shared)});
window.qaRelationshipPreview=slot=>{const rows=[...shared].map(([id,body])=>({id,body})),rel=[...records.values()].filter(x=>x?.sheet===slot&&x?.npc&&Number.isInteger(x.trust));const box=E('div');renderPlayerAdventure(box,rows,rel);return {adventure:box.textContent,journal:journalPlayerEntries(rows,[],[],rel).find(x=>x.id==='npc:N01')?.relationship}};
window.qaPlayerAdventure=()=>{const box=E('div');renderPlayerAdventure(box,[...shared].map(([id,body])=>({id,body})));return [...box.querySelectorAll('.journal-card')].map(c=>({className:c.className,title:c.querySelector('.content-view-title')?.textContent}))};
window.qaPersonalTrackers=async()=>{pack.personalClocks=[{id:'PCLOCK-QA',title:'Personal objective',sheet:'PC01',size:6,initial:2,playerDescription:'Private quest description'}];await strategyTrackerRefresh();const a=E('div'),b=E('div'),rows=[{id:'tracker:personal:A',body:{kind:'tracker',title:'Veteran objective',sheet:'PC01',min:0,max:6,value:2,active:true}},{id:'tracker:personal:B',body:{kind:'tracker',title:'Other objective',sheet:'PC02',min:0,max:6,value:1,active:true}}];renderPlayerTrackers(a,rows,qaSheets.filter(x=>x.id==='PC01'));renderPlayerTrackers(b,rows,qaSheets.filter(x=>x.id==='PC02'));return {a:a.textContent,b:b.textContent}};
window.qaPrivateLeverage=async()=>{pack.factions.push({id:'FC09',title:'Jessa leverage expires',size:8,completion:'Insurance neutralized',gm:'SECRET private advice'});records.get('strategy-state').clocks.FC09={ticks:4,size:8,active:true};records.set('tracker-config:campaign:FC09',{title:'Jessa leverage expires',description:'Private leverage risk',min:0,max:8,published:false,rules:[{id:'midpoint',at:4,direction:'up',text:'Private midpoint',share:true},{id:'completion',at:8,direction:'up',text:'SECRET pending completion',share:true}]});await strategyTrackerRefresh();const survivor=E('div'),other=E('div'),rows=[{id:'tracker:personal:FC09',body:{kind:'tracker',title:'Jessa leverage expires',sheet:'PC03',min:0,max:8,value:4,active:true,consequences:[{id:'midpoint',text:'Private midpoint',count:1}]}},{id:'tracker:campaign:FC09',body:{kind:'tracker',title:'LEGACY public leak',min:0,max:8,value:4,active:true}}];renderPlayerTrackers(survivor,rows,[{id:'PC03',body:{name:'Survivor QA'}}]);renderPlayerTrackers(other,rows,qaSheets.filter(x=>x.id==='PC01'));return {survivor:survivor.textContent,other:other.textContent}};
window.qaPersonalReady=async()=>{records.set('tracker-config:personal:PCLOCK-QA',{title:'Personal objective',description:'Private quest description',min:0,max:6,published:false,rules:[{id:'completion',at:6,direction:'up',text:'Personal development resolved',share:true}]});await strategyTrackerRefresh()};
window.qaPlayerTracks=()=>{const adventure=E('div'),campaign=E('div'),factions=E('div'),rows=[...shared].map(([id,body])=>({id,body}));renderPlayerAdventure(adventure,rows);rows.push({id:'tracker:faction:QA',body:{kind:'tracker',title:'QA faction standing',min:-3,max:3,value:1,active:true}});renderPlayerTrackers(campaign,rows,[],factions);return {adventure:adventure.textContent,campaign:campaign.textContent,factions:factions.textContent}};
window.qaJournal=()=>journalPlayerEntries([...shared].map(([id,body])=>({id,body})),[],[]);
shared.set('art:episode:E01',{kind:'illustration',title:'Adelphi',illustrationId:'l01',episode:'E01',order:0,text:''});
const qaVentureCards=[{id:'V-QA',body:{title:'Repair contract',description:'An optional repair commission.',audience:'all',kind:'contract',tier:1,scenes:['E01-S03'],condition:'',condition_scene:''}},{id:'VT-QA',body:{title:'Personal outing',description:'Meet an old friend.',audience:'PC01',kind:'story',tier:1,scenes:['E01-S03'],condition:'Meet the friend',condition_scene:'E01-S01'}}].map(x=>({...x,original:structuredClone(x.body)}));
const qaCycles=[],qaOffers=[],qaAttempts=[],qaUnlocks=[];
function qaAddOffers(scene){for(const v of qaVentureCards.filter(x=>x.body.scenes.includes(scene)&&(!x.body.condition||qaUnlocks.some(u=>u.venture_id===x.id))))if(!qaOffers.some(o=>o.scene===scene&&o.venture_id===v.id))qaOffers.push({scene,venture_id:v.id,audience:v.body.audience,body:v.body})}
db={rpc(name,args){if(name==='downtime_allowances')return Promise.resolve({data:qaSheets.map(s=>{const used=qaAttempts.filter(a=>a.sheet_id===s.id&&!a.paid&&qaCycles.some(c=>c.active&&c.scene===a.scene)).length;return {sheet_id:s.id,used,remaining:Math.max(0,2-used),cred:s.body.cred||0,paid:0}})});if(name==='ensure_venture_cards')return Promise.resolve({data:null});if(name==='activate_episode_ventures'){const scene='E01-S03';if(!qaCycles.some(c=>c.episode===args.p_episode)){for(const c of qaCycles)c.active=false;qaCycles.push({episode:args.p_episode,scene,active:true});qaAddOffers(scene)}return Promise.resolve({data:{}})}if(name==='close_episode_ventures'){for(const c of qaCycles.filter(x=>x.episode===args.p_episode))c.active=false;return Promise.resolve({data:null})}if(name==='unlock_venture'){qaUnlocks.push({venture_id:args.p_venture});for(const c of qaCycles.filter(x=>x.active))qaAddOffers(c.scene);return Promise.resolve({data:null})}if(name==='venture_attempt_step'){if(!qaAttempts.some(a=>a.scene===args.p_scene&&a.venture_id===args.p_venture&&a.sheet_id===args.p_sheet))qaAttempts.push({scene:args.p_scene,venture_id:args.p_venture,sheet_id:args.p_sheet,status:'requested',net_cred:null});return Promise.resolve({data:{}})}if(name==='save_npc_relationships'){for(const x of args.p_changes)records.set('relationship:'+x.sheet+':'+args.p_npc,{sheet:x.sheet,npc:args.p_npc,trust:x.trust});return Promise.resolve({data:null})}throw Error('Unexpected RPC '+name)},from(t){const ventures={venture_cards:qaVentureCards,venture_cycles:qaCycles,venture_offers:qaOffers,venture_attempts:qaAttempts,venture_unlocks:qaUnlocks,venture_runs:[],downtime_intervals:[]};if(t in ventures)return {select(){return this},eq(){return this},then(resolve){return Promise.resolve({data:structuredClone(ventures[t])}).then(resolve)}};if(t==='system_pressure'||t==='faction_status')return {select(){return this},eq(){return this},then(resolve){return Promise.resolve({data:[]}).then(resolve)}};if(t==='character_sheets'||t==='investigation_knowledge'){return {select(){return this},eq(){return this},then(resolve){return Promise.resolve({data:t==='character_sheets'?qaSheets:qaKnown}).then(resolve)}}}if(['reveals','gm_records','investigation_knowledge'].includes(t)){const map=t==='reveals'?shared:t==='gm_records'?records:new Map();let prefix='',ids=null;return {select(){return this},eq(){return this},like(k,v){prefix=v.replace('%','');return this},or(){return this},is(){return this},in(k,v){ids=v;return this},then(resolve){qaReadCalls.push({table:t,prefix,ids});return Promise.resolve({data:[...map].filter(([id])=>id.startsWith(prefix)&&(!ids||ids.includes(id))).map(([id,body])=>({id,body,recipient:null}))}).then(resolve)}}}return {select(){return this},eq(){return Promise.resolve({data:[{campaign_id:'fixture-campaign',role:'gm'}]})},in(){return Promise.resolve({data:[{id:'fixture-campaign',title:'The Last Directive'}]})}}}};
user={id:'fixture-gm'};
const qaPack={gmNoteAdditions:{'note:scene:E01-S01':'SECRET added scene context','note:material:npc-profile:N01':'SECRET dialogue starter'},factions:[{id:'FC01',title:'Campaign objective',size:8,completion:'Objective complete'}],organizations:[{id:'F01',title:'Example faction'}],characters:qaSheets.map(s=>({id:s.id,name:s.body.name})),episodes:[{id:'E01',title:"Dead Man's Cargo",gm:'SECRET GM overview',scenes:[
{id:'E01-S01',title:'Adelphi briefing',player:'Recover authenticated records.',gm:'SECRET GM briefing',equipmentIllustrationIds:['sh05'],rumourIds:['RUM1'],characterIntroductions:{N01:'A New Republic officer.'}},
{id:'E01-S02',title:'Karthos arrival',player:'Someone lives here.',gm:'Establish access.'},
{id:'E01-S03',title:'Communications tower',player:'Orders bear Halvek authorization.',gm:'SECRET external operator',clocks:[{id:'E01-C01',size:6,title:'Garrison alerted',trigger:'Security detects intrusion',completion:'Mobilize defenders'},{id:'E01-C02',size:4,title:'Recover encrypted archive',trigger:'Protected download',completion:'Unlock C001'},{id:'E01-C03',size:4,title:'Remote archive purge',trigger:'External operator detects intrusion',completion:'SECRET erase records'}],consequences:[{clock:'E01-C02',delta:2,label:'Standard download progress +2'}]}
]}],episodeResolution:[{id:'E01',fields:[],deps:[],checks:[{id:'E01-C1',target:'FC01',delta:1,label:'Authenticated orders',scenes:['E01-S03']},{id:'E01-W1',target:'FC01',delta:1,label:'Crew completes an independent between-episode objective'}]}],rumours:[{id:'RUM1',title:'Port chatter',playerDescription:'A freighter has missed its expected arrival.',gm:'SECRET source'}],clues:[{id:'C001',title:'Dead commander’s codes',source:'SECRET terminal',supports:'R01'},{id:'C099',title:'Unrelated evidence',gm:'SECRET unrelated'}],conclusions:[{id:'R01',title:'Military assets redirected'}],npcs:[{id:'N01',title:'Agent Example',gm:'SECRET NPC background'},{id:'N02',title:'Kael Rauth',gm:'SECRET hidden allegiance'},{id:'NEW01',title:'Unfamiliar contact',role:'SECRET private role',gm:'SECRET private notes'}]};
records.set('pack',qaPack);
const originalTrackers=strategyTrackers,originalRoster=gmNpcRoster;
strategyTrackers=async()=>{qaLoaded.push('trackers');return originalTrackers()};
gmNpcRoster=()=>{qaLoaded.push('roster');return originalRoster()};
const skipPanel=name=>async()=>{qaLoaded.push(name)};
strategyPanel=skipPanel('state');factionTurnPanel=skipPanel('factions');investigationPanel=skipPanel('investigation');continuityPanel=skipPanel('continuity');personalStoryPanel=skipPanel('personal');crewPanel=skipPanel('crew');shipUpgradePanel=skipPanel('upgrade');maintenancePanel=skipPanel('maintenance');gmCharacterSheets=skipPanel('characters');rollInbox=skipPanel('rolls');downtimePanel=skipPanel('downtime');gmHistory=skipPanel('history');gmInvitations=skipPanel('invites');
await choose();
`;
html=html.replace(startup,()=>fixture);
const browser=await chromium.launch({headless:true,...(process.env.QA_CHROMIUM_PATH?{executablePath:process.env.QA_CHROMIUM_PATH}:{}),args:["--no-sandbox"]});
const results=[];
async function startupCheck(mode){
 const page=await browser.newPage({viewport:{width:390,height:844}}),base=live||'https://qa.invalid/cloud.html';
 const errors=[];page.on('pageerror',e=>errors.push(e.message));
 let trackerVersion='';
 await page.route('**/*',async route=>{
  const u=new URL(route.request().url());
  if(u.href===base)return route.fulfill({contentType:'text/html',body:source});
  if(u.hostname==='cdn.jsdelivr.net'&&u.pathname.includes('supabase-js')){
   const stub='export function createClient(){return {auth:{getSession:async()=>({data:{session:'+ (mode==='session'?'{}':'null') +'}}),getUser:async()=>({data:{user:{id:"qa-user"}}})},from(t){return {select(){return this},eq(){return Promise.resolve({data:[{campaign_id:"qa-campaign",role:"gm"}]})},in(){return Promise.resolve({data:[{id:"qa-campaign",title:"The Last Directive"}]})}}}}}';
   return route.fulfill({contentType:'text/javascript',headers:{'Access-Control-Allow-Origin':'*'},body:stub});
  }
  if(/\.mjs$/.test(u.pathname)){
   const name=u.pathname.split('/').pop();
   if(name==='trackers.mjs'){trackerVersion=u.searchParams.get('v')||'';if(mode==='failure'||!trackerVersion)return route.fulfill({contentType:'text/javascript',body:'export const oldModule=true;'})}
   return route.fulfill({contentType:'text/javascript',body:await readFile(name,'utf8')});
  }
  return route.abort();
 });
 await page.goto(base);
 if(mode==='failure')await page.getByRole('button',{name:'Retry',exact:true}).waitFor({state:'visible'});
 else if(mode==='session')await page.locator('.campaign-choice').waitFor({state:'visible'});
 else await page.getByRole('button',{name:'Sign in',exact:true}).waitFor({state:'visible'});
 assert(trackerVersion,'Browser must request a versioned tracker module');
 if(mode!=='failure')assert.deepEqual(errors,[]);
 await page.close();
}
try{
 await startupCheck('login');await startupCheck('session');await startupCheck('failure');
 console.log('Startup QA passed: sign-in, remembered session campaign selector, module failure recovery');
 for(const width of [320,375,390,768,1280]){
   const page=await browser.newPage({viewport:{width,height:900}});
   const base=live||'https://qa.invalid/cloud.html';
   const errors=[];
   page.on('pageerror',e=>errors.push(e.message));
   page.on('dialog',d=>d.accept());
   await page.route('**/*',async route=>{
     const u=new URL(route.request().url());
     if(u.href===base){return route.fulfill({contentType:'text/html',body:html})}
     if(u.pathname.endsWith('/rules.mjs')||u.pathname.endsWith('/concepts.mjs')||u.pathname.endsWith('/locations.mjs')||u.pathname.endsWith('/characters.mjs')||u.pathname.endsWith('/plots.mjs')||u.pathname.endsWith('/trackers.mjs')||u.pathname.endsWith('/loading.mjs')||u.pathname.endsWith('/relationships.mjs')){
       return route.fulfill({contentType:'text/javascript',body:await readFile(u.pathname.split('/').pop(),'utf8')});
     }
     if(u.hostname==='cdn.jsdelivr.net'&&u.pathname.includes('supabase-js')){
       return route.fulfill({contentType:'text/javascript',headers:{'Access-Control-Allow-Origin':'*'},body:'export function createClient(){throw new Error("QA must not use real authentication")}'});
     }
     if(/\/assets\/(illustrations\/(?:l0[123]|sh05|sh0[23]-cutout)|portraits\/n01)\.webp$/.test(u.pathname))return route.fulfill({contentType:'image/webp',body:await readFile(u.pathname.slice(u.pathname.lastIndexOf('/assets/')+1))});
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
   assert.deepEqual(await page.locator('nav.nav button').evaluateAll(buttons=>buttons.map(b=>b.dataset.group)),['adventure','characters','ship','strategy','journal','port','rules','history']);
   assert.equal(await page.locator('.episode-header details[open]').count(),0,'Episode header accordions start closed');
   assert.deepEqual(await page.evaluate(()=>window.qaLoaded()),[],'Adventure must be ready without loading any other tab');
   assert.equal(await page.locator('[data-group="strategy"].app-panel').count(),0);
   const initialReads=await page.evaluate(()=>window.qaReadCalls());
   const cardReads=initialReads.filter(r=>r.ids||r.prefix);assert(cardReads.length<=5,'Adventure card reads should be batched: '+JSON.stringify(initialReads));
   for(const summary of await page.locator('.episode-header details > summary').all())await summary.click();
   await page.locator('.episode-header .publication-switch').first().waitFor({state:'visible'});

   await page.locator('.scene-nav select').waitFor({state:'visible'});
   assert.equal(await page.locator('.story-guide .shared-scene').count(),1);
   assert.equal(await page.getByRole('button',{name:'Read full episode narrative',exact:true}).count(),0);
   const ordering=await page.locator('.episode-header, .scene-nav, .story-guide').evaluateAll(els=>els.map(e=>e.className.split(' ')[0]));
   assert.deepEqual(ordering,['episode-header','scene-nav','story-guide']);
   assert.equal(await page.getByText('All scenes — routes and branching options',{exact:true}).count(),0);
   const overview=page.locator('.episode-header .episode-overview-content');
   assert.equal(await page.locator('.episode-header summary').filter({hasText:/^Previously$/}).count(),0);
   assert.equal(await overview.locator('.material-card h4').count(),0);
   assert.equal(await overview.locator('.episode-gm-notes').count(),0);
   assert.equal(await overview.locator('.publication-clocks').count(),0);
   assert.equal(await page.locator('.story-guide > .episode-clock-section').count(),1);
   assert.equal(await page.locator('.story-guide > .shared-scene + .episode-clock-section').count(),1);
   assert.equal(await page.locator('.story-guide + details > summary').innerText(),'Episode resolution');
   assert(await page.locator('.story-guide + details').isVisible(),'Episode resolution is visible even in the first scene');
   assert(await page.locator('.story-guide + details').evaluate(d=>d.open),'Episode resolution with prepared consequences starts open');
   assert(await page.locator('.story-guide + details').getByRole('button',{name:'Go to episode close'}).isVisible());
   assert.equal(await page.locator('.story-guide + details').getByText('Record before moving on',{exact:true}).count(),0);
   assert.equal(await page.locator('summary').filter({hasText:/^Episode downtime$/}).count(),0);
   assert.equal(await page.locator('.story-guide + details').getByText(/Next prepared episode|Read next episode narrative|Episode resolution and conditional consequences|Post-adventure downtime/).count(),0);


   assert.equal(await overview.getByRole('button',{name:'GM notes: Player Briefing'}).count(),1);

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
   if(width===375){
     const confirmation=page.locator('dialog.confirmation-dialog');
     async function chooseConfirmation(action){await confirmation.getByRole('button',{name:action,exact:true}).click();await confirmation.waitFor({state:'detached'});await page.waitForFunction(()=>!window.qaBusy())}
     async function assertView(card){await card.locator('.content-view-text').waitFor({state:'visible'});assert.equal(await card.locator('textarea:visible').count(),0);assert.equal(await card.getByRole('button',{name:'Edit',exact:true}).count(),1);assert.equal(await card.getByRole('button',{name:'Save',exact:true}).count(),0)}
     async function startEdit(card){await card.getByRole('button',{name:'Edit',exact:true}).click();await card.locator('textarea').waitFor({state:'visible'});assert.equal(await card.getAttribute('data-mode'),'edit')}
     async function testNarrativeCard(card,id,label){
       await assertView(card);
       const original=await card.locator('.content-view-text').innerText();
       await startEdit(card);
       const titleField=card.getByRole('textbox',{name:'Player-visible title'});
       assert.equal(await titleField.evaluate(el=>el.parentElement.textContent.trim()),'');
       assert.equal(await titleField.evaluate(el=>getComputedStyle(el).fontWeight),'700');
       const revert=card.getByRole('button',{name:'Revert to original'}),save=card.getByRole('button',{name:'Save',exact:true}),toggle=card.getByRole('switch',{name:'Publish '+label});
       assert(await revert.isDisabled());
       await card.locator('textarea').fill('Discard this edit');
       await card.getByRole('button',{name:'Cancel edit'}).click();await chooseConfirmation('Discard');await assertView(card);
       assert.equal(await card.locator('.content-view-text').innerText(),original);
       await startEdit(card);await card.locator('textarea').fill('Unpublished draft for '+label);
       assert(await revert.isEnabled());await save.click();await assertView(card);
       assert(!(''+id in (await page.evaluate(()=>window.qaRecords())).shared));
       await startEdit(card);await revert.click();await assertView(card);assert.equal(await card.locator('.content-view-text').innerText(),original);
       await startEdit(card);assert(await revert.isDisabled());await card.getByRole('button',{name:'Cancel edit'}).click();await assertView(card);
       await toggle.click();await startEdit(card);await card.locator('textarea').fill('Shared edit for '+label);await save.click();
       await chooseConfirmation('Cancel');assert.equal((await page.evaluate(()=>window.qaRecords())).shared[id].text,original.trim());
       await save.click();await chooseConfirmation('Save & publish');await assertView(card);assert.equal((await page.evaluate(()=>window.qaRecords())).shared[id].text,'Shared edit for '+label);
       await startEdit(card);await revert.click();await chooseConfirmation('Cancel');assert.equal(await card.locator('textarea').inputValue(),'Shared edit for '+label);
       await revert.click();await chooseConfirmation('Revert & publish');await assertView(card);assert.equal((await page.evaluate(()=>window.qaRecords())).shared[id].text,original.trim());
       await toggle.click();await chooseConfirmation('Cancel');assert.equal(await toggle.getAttribute('aria-checked'),'true');
       await toggle.click();await chooseConfirmation('Unpublish');assert(!(id in (await page.evaluate(()=>window.qaRecords())).shared));
       assert.equal(await card.getByRole('button',{name:/Update published/}).count(),0);
     }
     const crawl=page.locator('.episode-header [data-material-kind=crawl]');
     assert.equal(await crawl.locator('h4').count(),0);
     await testNarrativeCard(crawl,'crawl:E01','Opening crawl');
     await testNarrativeCard(overview.locator('.material-card'),'episode-brief:E01','Player Briefing');

     const notesModal=page.locator('dialog.material-notes-dialog');
     async function openNotes(card,label){await card.getByRole('button',{name:'GM notes: '+label,exact:true}).click();const notesBox=notesModal.locator('.read-first');await assertView(notesBox);await startEdit(notesBox);const note=notesModal.getByRole('textbox',{name:'GM-only information'});await note.waitFor();return note}
     async function closeNotes(){await notesModal.getByRole('button',{name:'Close',exact:true}).click();await notesModal.waitFor({state:'detached'})}
     const crawlNotes=await openNotes(crawl,'Opening crawl');
     assert.equal(await crawlNotes.inputValue(),'');
     await crawlNotes.fill('Discarded private notes');
     await notesModal.getByRole('button',{name:'Cancel edit'}).click();await chooseConfirmation('Discard');await assertView(notesModal.locator('.read-first'));
     assert.equal(await notesModal.locator('.content-view-text').innerText(),'No GM notes yet.');
     await startEdit(notesModal.locator('.read-first'));await crawlNotes.fill('SECRET opening notes');
     await notesModal.getByRole('button',{name:'Save GM notes'}).click();await assertView(notesModal.locator('.read-first'));
     assert.equal(await notesModal.locator('.content-view-text').innerText(),'SECRET opening notes');await closeNotes();
     assert.equal((await page.evaluate(()=>window.qaRecords())).private['note:crawl:E01'],'SECRET opening notes');
     const gmNotes=await openNotes(overview.locator('.material-card'),'Player Briefing');
     assert.equal(await gmNotes.inputValue(),'SECRET GM overview');
     await gmNotes.fill('SECRET GM overview\n\nSECRET personal addition');
     await notesModal.getByRole('button',{name:'Save GM notes'}).click();await closeNotes();
     assert.equal((await page.evaluate(()=>window.qaRecords())).private['note:episode:E01'],'SECRET GM overview\n\nSECRET personal addition');
     assert(!('note:episode:E01' in (await page.evaluate(()=>window.qaRecords())).shared));
     await page.evaluate(()=>window.qaOpenModule());
     const overviewModule=page.locator('dialog.module-dialog');
     assert.equal(await overviewModule.locator('summary').filter({hasText:/^Previously$/}).count(),0);
     const moduleNotes=await openNotes(overviewModule.locator('[data-material-kind=briefing]'),'Player Briefing');
     assert.equal(await moduleNotes.inputValue(),'SECRET GM overview\n\nSECRET personal addition');
     await moduleNotes.fill('SECRET edited in full module');
     await notesModal.getByRole('button',{name:'Save GM notes'}).click();await closeNotes();
     await overviewModule.getByRole('button',{name:'Close module'}).click();
     const reopenedNotes=await openNotes(overview.locator('.material-card'),'Player Briefing');
     assert.equal(await reopenedNotes.inputValue(),'SECRET edited in full module');await closeNotes();
     await page.locator('.scene-nav select').selectOption('0');
     const scene=page.locator('.story-guide .shared-scene');
     const material=scene.locator('.player-publication');
     const text=scene.locator(':scope > .material-card');
     await assertView(text);await startEdit(text);
     const sceneTitle=text.getByRole('textbox',{name:'Player-visible title'});
     assert.equal(await sceneTitle.evaluate(el=>el.parentElement.textContent.trim()),'');
     assert.equal(await sceneTitle.evaluate(el=>getComputedStyle(el).fontWeight),'700');
     await text.getByRole('button',{name:'Cancel edit'}).click();await assertView(text);
     assert.deepEqual(await scene.locator(':scope > h3, :scope > .material-card, :scope > .scene-gm-notes, :scope > .scene-player-material').evaluateAll(els=>els.map(e=>e.matches('h3')?'title':e.matches('.material-card')?'read-aloud':e.matches('.scene-gm-notes')?'gm-notes':'player-material')),['title','read-aloud','player-material']);
     assert.equal(await text.locator('h4').count(),0);
     const sceneNote=await openNotes(text,'Scene read-aloud');
     assert((await sceneNote.inputValue()).includes('SECRET legacy personal note'));
     assert((await sceneNote.inputValue()).includes('SECRET added scene context'));
     assert.equal(await notesModal.locator('.gm-clock-guidance').count(),0);
     await sceneNote.fill('SECRET edited scene notes');
     await notesModal.getByRole('button',{name:'Save GM notes'}).click();await closeNotes();
     assert.equal((await page.evaluate(()=>window.qaRecords())).private['note:scene:E01-S01'],'SECRET edited scene notes');
     assert.equal(await material.locator('.scene-location-card').count(),2);
     assert.equal(await material.locator('.scene-location-card select').count(),0);assert.equal(await material.locator('.scene-character-card select:visible').count(),0);
     assert.equal(await page.locator('.episode-header .scene-location-card').count(),0);
     const baseCard=material.locator('[data-location-id="l01"]'),roomCard=material.locator('[data-location-id="l02"]');
     await assertView(baseCard);assert.equal(await baseCard.locator('.content-view-title').innerText(),'Adelphi Base');
     await assertView(roomCard);assert.equal(await roomCard.locator('.content-view-title').innerText(),'Adelphi briefing room');
     assert((await roomCard.locator('.content-view-text').innerText()).includes('holographic planning table'));
     const baseSwitch=baseCard.getByRole('switch'),roomSwitch=roomCard.getByRole('switch');
     await baseSwitch.waitFor();
     assert.equal(await baseSwitch.getAttribute('aria-checked'),'true');
     await roomSwitch.click();
     let locationState=(await page.evaluate(()=>window.qaRecords())).shared;
     assert(locationState['art:episode:E01']);
     assert.equal(locationState['art:E01-S01:l02'].title,'Adelphi briefing room');
     assert(locationState['art:E01-S01:l02'].text.length>40);
     await baseSwitch.click();await chooseConfirmation('Cancel');assert.equal(await baseSwitch.getAttribute('aria-checked'),'true');
     await baseSwitch.click();await chooseConfirmation('Unpublish');
     locationState=(await page.evaluate(()=>window.qaRecords())).shared;
     assert(!locationState['art:episode:E01']);
     assert(locationState['art:E01-S01:l02']);
     assert((await page.evaluate(()=>window.qaJournal())).some(x=>x.id==='art:l02'&&x.text.length>40));
     await roomSwitch.click();await chooseConfirmation('Unpublish');
     assert(!(await page.evaluate(()=>window.qaJournal())).some(x=>x.id==='art:l02'));
     await roomSwitch.click();
     assert.equal(await material.locator('.scene-character-card').count(),1);
     assert.deepEqual(await material.locator('.scene-material-cards > .journal-card').evaluateAll(cards=>cards.map(c=>[...c.classList].find(n=>/^scene-.*-card$/.test(n)))),['scene-location-card','scene-location-card','scene-character-card','scene-equipment-card']);
     const equipmentCard=material.locator('.scene-equipment-card');await assertView(equipmentCard);
     assert.equal(await equipmentCard.locator('.content-view-title').innerText(),'Imperial fighter');
     await equipmentCard.locator('img').evaluate(img=>img.decode());
     async function assertThumbnail(card){
       const image=card.locator('.scene-card-art img');await image.scrollIntoViewIfNeeded();await image.evaluate(img=>img.decode());
       const geometry=await card.locator('.scene-card-header').evaluate(header=>{const art=header.querySelector('.scene-card-art'),a=art.getBoundingClientRect(),t=header.querySelector('.content-view-title').getBoundingClientRect(),d=header.querySelector('.content-view-text').getBoundingClientRect(),im=art.querySelector('img');return {width:a.width,height:a.height,natural:im.naturalWidth,right:a.right,titleLeft:t.left,textLeft:d.left,top:a.top,textTop:d.top,bottom:a.bottom}});
       assert(geometry.natural>0&&geometry.width>=60&&geometry.height>=60,'Thumbnail must load and have a visible size');
       assert(geometry.right<=geometry.titleLeft&&geometry.right<=geometry.textLeft,'Thumbnail must sit left of title and description');
       assert(geometry.textTop<geometry.bottom,'Description starts alongside thumbnail');
     }
     await assertThumbnail(equipmentCard);
     await equipmentCard.getByRole('switch').click();
     assert((await page.evaluate(()=>window.qaJournal())).some(x=>x.id==='art:sh05'&&x.category==='Equipment'));
     assert.equal(await material.getByRole('button',{name:'Plots & Rumours',exact:true}).count(),0);
     const sceneResolution=page.locator('.story-guide details').filter({has:page.locator('summary').getByText('Scene resolution',{exact:true})});
     if(!await sceneResolution.evaluate(d=>d.open))await sceneResolution.locator('summary').click();
     await sceneResolution.getByRole('button',{name:'Port chatter',exact:true}).waitFor();
     const consequences=sceneResolution.locator('.resolution-consequences');
     const venturesCategory=consequences.locator('.resolution-venture-category');
     await venturesCategory.getByRole('heading',{name:'Ventures',exact:true}).waitFor();
     assert.equal(await venturesCategory.locator('.resolution-row .resolution-reference').innerText(),'Personal outing');
     assert.equal(await venturesCategory.locator('.resolution-row .resolution-apply').innerText(),'Unlock');
     const plotHeading=consequences.getByRole('heading',{name:'Plots & Rumours',exact:true});
     assert.equal(await plotHeading.evaluate(h=>getComputedStyle(h).fontSize),await venturesCategory.locator('h5').evaluate(h=>getComputedStyle(h).fontSize));
     assert.equal(await sceneResolution.getByRole('button',{name:/Relationship consequence|Episode clock consequence/}).count(),0);

     assert.equal(await sceneResolution.getByRole('heading',{name:'Campaign clocks',exact:true}).count(),0);
     assert.equal(await sceneResolution.getByRole('heading',{name:'Episode and scene clocks',exact:true}).count(),0);
     await sceneResolution.getByRole('button',{name:'Port chatter',exact:true}).click();
     const plotsPanel=page.locator('.app-panel').filter({has:page.getByRole('heading',{name:'Plots & Rumours',exact:true})});
     await plotsPanel.getByRole('combobox',{name:'Scene',exact:true}).waitFor();
     assert.equal(await plotsPanel.getByRole('combobox',{name:'Scene',exact:true}).inputValue(),'All');
     assert.deepEqual((await page.evaluate(()=>window.qaLoaded())).filter(x=>x==='roster'||x==='trackers').sort(),['roster','trackers']);
     const plotCard=plotsPanel.locator('[data-plot-id=RUM1]');await assertView(plotCard);
     const plotOriginal='A freighter has missed its expected arrival.';
     assert.equal(await plotCard.locator('.content-view-title').innerText(),'Port chatter');
     assert.equal(await plotCard.locator('.content-view-text').innerText(),plotOriginal);
     const plotNotes=await openNotes(plotCard,'Port chatter');assert.equal(await plotNotes.inputValue(),'SECRET source');
     await plotNotes.fill('SECRET revised source');await notesModal.getByRole('button',{name:'Save GM notes'}).click();await closeNotes();
     const plotToggle=plotCard.getByRole('switch');
     await plotToggle.click();await chooseConfirmation('Cancel');assert.equal(await plotToggle.getAttribute('aria-checked'),'false');
     await plotToggle.click();await chooseConfirmation('Publish');
     const plotState=await page.evaluate(()=>window.qaRecords()),plotRef=plotState.private['plot-ref:RUM1'],plotKey='plot:strategy:'+plotRef;
     assert.match(plotRef,/^[a-f0-9-]{36}$/);assert.equal(plotState.shared[plotKey].text,plotOriginal);
     assert(!JSON.stringify(plotState.shared).includes('RUM1'));assert(!JSON.stringify(plotState.shared).includes('SECRET'));
     assert.equal(plotState.private['note:material:plot:RUM1'],'SECRET revised source');
     assert((await page.evaluate(()=>window.qaJournal())).some(x=>x.id==='plot:'+plotRef&&x.category==='Plots & Rumours'));
     await startEdit(plotCard);assert(await plotCard.getByRole('button',{name:'Revert to original'}).isDisabled());
     await plotCard.locator('textarea').fill('The freighter is overdue.');
     await plotCard.getByRole('button',{name:'Save',exact:true}).click();await chooseConfirmation('Cancel');
     assert.equal((await page.evaluate(()=>window.qaRecords())).shared[plotKey].text,plotOriginal);
     await plotCard.getByRole('button',{name:'Save',exact:true}).click();await chooseConfirmation('Save & publish');await assertView(plotCard);
     assert.equal((await page.evaluate(()=>window.qaRecords())).shared[plotKey].text,'The freighter is overdue.');
     await startEdit(plotCard);await plotCard.getByRole('button',{name:'Revert to original'}).click();await chooseConfirmation('Revert & publish');await assertView(plotCard);
     assert.equal((await page.evaluate(()=>window.qaRecords())).shared[plotKey].text,plotOriginal);
     await plotToggle.click();await chooseConfirmation('Cancel');assert.equal(await plotToggle.getAttribute('aria-checked'),'true');
     await plotToggle.click();await chooseConfirmation('Unpublish');assert(!(plotKey in (await page.evaluate(()=>window.qaRecords())).shared));
     await plotToggle.click();await chooseConfirmation('Publish');
     await page.getByRole('button',{name:'Adventure',exact:true}).click();

     assert.equal(await material.getByRole('textbox',{name:'Card summary',exact:true}).count(),0);
     assert.equal(await material.locator('.scene-material-fields label').count(),0);
     assert.equal(await material.getByRole('textbox',{name:'Description',exact:true}).count(),0);
     await roomCard.locator('.scene-card-art').scrollIntoViewIfNeeded();
     await roomCard.locator('.scene-card-art img').evaluate(img=>img.decode());
     const locationLayout=await roomCard.locator('.scene-card-header').evaluate(header=>{const art=header.querySelector('.scene-card-art').getBoundingClientRect(),title=header.querySelector('.content-view-title').getBoundingClientRect();return {width:header.getBoundingClientRect().width,imageWidth:art.width,imageBottom:art.bottom,titleTop:title.top}});
     assert(Math.abs(locationLayout.width-locationLayout.imageWidth)<1,'Location art should fill the card width');
     assert(locationLayout.imageBottom<=locationLayout.titleTop,'Location title should be below the image');
     const characterLayout=await material.locator('.scene-character-card .scene-card-header').evaluate(header=>{const art=header.querySelector('.scene-card-art').getBoundingClientRect(),title=header.querySelector('.content-view-title').getBoundingClientRect();return {imageRight:art.right,titleLeft:title.left}});
     assert(characterLayout.imageRight<=characterLayout.titleLeft,'Character art remains beside the title');await assertThumbnail(material.locator('.scene-character-card'));
     for(const card of await material.locator('.journal-card').all()){
       assert.equal(await card.locator('.publication-actions > .gm-notes-action').count(),1);
       assert.equal(await card.locator('.publication-actions > button[aria-label="Save"] + .gm-notes-action').count(),1);
     }

     assert.equal(await material.getByRole('button',{name:'Details',exact:true}).count(),0);
     assert.equal(await material.locator('.journal-card-open').count(),0);
     const roomOriginal=await roomCard.locator('.content-view-text').innerText();
     await startEdit(roomCard);
     assert(await roomCard.getByRole('button',{name:'Revert to original'}).isDisabled());
     await roomCard.getByRole('textbox',{name:'Description'}).fill('Updated public location description.');
     await openNotes(roomCard,'Adelphi briefing room');
     let dialog=page.locator('dialog.execution-dialog');
     assert.equal(await dialog.getByRole('textbox',{name:'Description'}).count(),0);
     assert.equal(await dialog.getByRole('textbox',{name:'Title',exact:true}).count(),0);
     await dialog.getByRole('textbox',{name:'GM-only information'}).fill('SECRET location detail');
     await dialog.getByRole('button',{name:'Save GM notes'}).click();
     await dialog.getByRole('button',{name:'Close',exact:true}).click();
     assert.equal(await roomCard.getByRole('textbox',{name:'Description'}).inputValue(),'Updated public location description.');
     assert.notEqual((await page.evaluate(()=>window.qaRecords())).shared['art:E01-S01:l02'].text,'Updated public location description.');
     await roomCard.getByRole('button',{name:'Save',exact:true}).click();await chooseConfirmation('Cancel');
     assert.notEqual((await page.evaluate(()=>window.qaRecords())).shared['art:E01-S01:l02'].text,'Updated public location description.');
     await roomCard.getByRole('button',{name:'Save',exact:true}).click();await chooseConfirmation('Save & publish');
     let cardState=await page.evaluate(()=>window.qaRecords());
     assert.equal(cardState.shared['art:E01-S01:l02'].text,'Updated public location description.');
     assert.equal(cardState.private['note:material:location:l02'],'SECRET location detail');
     await assertView(roomCard);await startEdit(roomCard);await roomCard.getByRole('button',{name:'Revert to original'}).click();await chooseConfirmation('Revert & publish');await assertView(roomCard);
     assert.equal((await page.evaluate(()=>window.qaRecords())).shared['art:E01-S01:l02'].text,roomOriginal);
     await startEdit(roomCard);assert(await roomCard.getByRole('button',{name:'Revert to original'}).isDisabled());await roomCard.getByRole('button',{name:'Cancel edit'}).click();
     const npcCard=material.locator('[data-npc-id="N01"]');
     await assertView(npcCard);await startEdit(npcCard);await npcCard.getByRole('textbox',{name:'Description'}).fill('Updated public character description.');
     await npcCard.getByRole('combobox',{name:'Veteran',exact:true}).selectOption('2');await npcCard.getByRole('combobox',{name:'Defector',exact:true}).selectOption('-1');
     await npcCard.getByRole('button',{name:'Save',exact:true}).click();
     await openNotes(npcCard,'Agent Example');
     dialog=page.locator('dialog.execution-dialog');
     assert((await dialog.getByRole('textbox',{name:'GM-only information'}).inputValue()).includes('SECRET NPC background'));
     assert((await dialog.getByRole('textbox',{name:'GM-only information'}).inputValue()).includes('SECRET dialogue starter'));
     assert.equal(await dialog.getByRole('textbox',{name:'Description'}).count(),0);
     await dialog.getByRole('textbox',{name:'GM-only information'}).fill('SECRET revised NPC background');
     await dialog.getByRole('button',{name:'Save GM notes'}).click();
     await dialog.getByRole('button',{name:'Close',exact:true}).click();
     assert(!('npc-profile:N01' in (await page.evaluate(()=>window.qaRecords())).shared));
     await npcCard.getByRole('switch').click();
     cardState=await page.evaluate(()=>window.qaRecords());
     assert.equal(cardState.shared['npc-profile:N01'].text,'Updated public character description.');
     assert.equal(cardState.private['relationship:PC01:N01'].trust,2);assert.equal(cardState.private['relationship:PC02:N01'].trust,-1);assert(!('relationship' in cardState.shared['npc-profile:N01']));
     const p1=await page.evaluate(()=>window.qaRelationshipPreview('PC01')),p2=await page.evaluate(()=>window.qaRelationshipPreview('PC02'));assert.equal(p1.journal,2);assert.equal(p2.journal,-1);assert(p1.adventure.includes('Relationship: +2'));assert(!p1.adventure.includes('Relationship: −1'));assert(p2.adventure.includes('Relationship: −1'));
     const playerMaterials=await page.evaluate(()=>window.qaPlayerAdventure());
     const charIndex=playerMaterials.findIndex(c=>c.title==='Agent Example'),equipmentIndex=playerMaterials.findIndex(c=>c.title==='Imperial fighter');assert(charIndex>=0&&equipmentIndex>charIndex,'Published equipment follows characters in player Adventure');assert.equal(playerMaterials.findIndex(c=>c.title==='Port chatter'),-1,'Plot moved to Strategy');
     assert.equal(cardState.private['note:material:npc-profile:N01'],'SECRET revised NPC background');
     await startEdit(npcCard);await npcCard.getByRole('textbox',{name:'Description'}).fill('A revised public character description.');
     await npcCard.getByRole('button',{name:'Save',exact:true}).click();await chooseConfirmation('Save & publish');
     assert.equal((await page.evaluate(()=>window.qaRecords())).shared['npc-profile:N01'].text,'A revised public character description.');
     await assertView(npcCard);await startEdit(npcCard);await npcCard.getByRole('button',{name:'Revert to original'}).click();await chooseConfirmation('Revert & publish');await assertView(npcCard);
     assert.equal((await page.evaluate(()=>window.qaRecords())).shared['npc-profile:N01'].text,'A New Republic officer.');assert.equal((await page.evaluate(()=>window.qaRecords())).private['relationship:PC01:N01'].trust,2);
     await startEdit(npcCard);assert(await npcCard.getByRole('button',{name:'Revert to original'}).isDisabled());await npcCard.getByRole('button',{name:'Cancel edit'}).click();
     assert(!JSON.stringify(cardState.shared).includes('SECRET'));
     await startEdit(text);await text.locator('textarea').fill('Briefing approved for players.');
     await text.getByRole('button',{name:'Save',exact:true}).click();
     assert(!('E01-S01' in (await page.evaluate(()=>window.qaRecords())).shared));
     const publish=text.getByRole('switch',{name:'Publish Scene read-aloud'});
     await publish.click();
     assert.equal(await publish.getAttribute('aria-checked'),'true');
     assert.equal((await page.evaluate(()=>window.qaRecords())).shared['E01-S01'].text,'Briefing approved for players.');
     await startEdit(text);await text.locator('textarea').fill('Revised briefing.');
     await text.getByRole('button',{name:'Save',exact:true}).click();await chooseConfirmation('Cancel');
     assert.equal((await page.evaluate(()=>window.qaRecords())).shared['E01-S01'].text,'Briefing approved for players.');
     await text.getByRole('button',{name:'Save',exact:true}).click();await chooseConfirmation('Save & publish');
     assert.equal((await page.evaluate(()=>window.qaRecords())).shared['E01-S01'].text,'Revised briefing.');
     // Scene task controls were intentionally removed in 745f974.
     assert.equal(await page.getByRole('button',{name:'Recovery contract',exact:true}).count(),0);
     await page.evaluate(()=>window.qaOpenModule());
     const module=page.locator('dialog.module-dialog');
     const chapter=module.locator('.module-chapter').first();
     assert.equal(await module.locator('.shared-scene').count(),3);
     assert.equal(await module.locator('.episode-overview-content .publication-clocks').count(),0);
     assert.equal(await module.locator('.module-chapter + .episode-clock-section').count(),1);
     assert.equal(await module.locator('.episode-clock-section + details > summary').innerText(),'Episode resolution');

     const moduleText=chapter.locator(':scope > .material-card');
     const moduleSceneNote=await openNotes(moduleText,'Scene read-aloud');
     assert.equal(await moduleSceneNote.inputValue(),'SECRET edited scene notes');
     assert.equal(await notesModal.locator('.gm-clock-guidance').count(),0);await closeNotes();
     await assertView(moduleText);
     assert.equal(await moduleText.locator('.content-view-text').innerText(),'Revised briefing.');
     const modulePublish=moduleText.getByRole('switch',{name:'Publish Scene read-aloud'});
     assert.equal(await modulePublish.getAttribute('aria-checked'),'true');
     await modulePublish.click();await chooseConfirmation('Unpublish');
     assert.equal(await modulePublish.getAttribute('aria-checked'),'false');
     assert(!('E01-S01' in (await page.evaluate(()=>window.qaRecords())).shared));
     const tower=module.locator('.module-chapter').nth(2);
     assert.equal(await tower.locator('.publication-clocks').getByText('Clock guidance',{exact:true}).count(),0);
     const towerResolution=tower.locator('details').filter({has:page.locator('summary').getByText('Scene resolution',{exact:true})});
     if(!await towerResolution.evaluate(d=>d.open))await towerResolution.locator('summary').click();
     await towerResolution.locator('[data-resolution-id="E01-S03:rule:0"]').waitFor();
     assert.equal(await towerResolution.getByRole('button',{name:/Relationship consequence|Episode clock consequence/}).count(),0);
     assert.equal(await towerResolution.getByRole('heading',{name:'Ventures',exact:true}).count(),0);

     assert.equal(await towerResolution.locator('.resolution-clock-note').count(),0);
     assert.equal(await towerResolution.locator('[data-resolution-id="E01-S03:rule:0"] .resolution-reference').innerText(),'Recover encrypted archive');
     assert.equal(await towerResolution.locator('[data-resolution-id="E01-S03:rule:0"] .resolution-apply').innerText(),'+2');
     assert.equal(await towerResolution.locator('[data-resolution-id="E01-C1"] .resolution-reference').innerText(),'Campaign objective');
     assert.equal(await towerResolution.locator('[data-resolution-id="E01-C1"] .resolution-apply').innerText(),'+1');
     assert.equal(await towerResolution.locator('[data-resolution-id]:not(:has(.resolution-reference)), [data-resolution-id]:not(:has(.resolution-apply))').count(),0);
     assert.equal(await towerResolution.locator('[data-resolution-id="E01-W1"]').count(),0);
     assert.deepEqual(await towerResolution.locator('.resolution-consequences h5').allTextContents(),['Campaign clocks','Episode and scene clocks','Plots & Rumours']);
     const episodeResolution=module.locator('.episode-clock-section + details');
     if(!await episodeResolution.evaluate(d=>d.open))await episodeResolution.locator('summary').click();
     await episodeResolution.locator('[data-resolution-id="E01-W1"]').waitFor();
     assert.deepEqual(await episodeResolution.locator('[data-resolution-id]').evaluateAll(rows=>rows.map(r=>r.dataset.resolutionId)),['E01-W1']);
     assert.deepEqual(await episodeResolution.locator('.resolution-consequences h5').allTextContents(),['Campaign clocks']);
     assert.equal(await episodeResolution.locator('.resolution-venture-category').count(),0);
     assert.equal(await episodeResolution.getByRole('button',{name:'Open episode downtime',exact:true}).count(),1);
     assert.equal(await module.locator('summary').filter({hasText:/^Episode downtime$/}).count(),0);


     assert.equal(await module.locator('.module-chapter').first().locator(':scope > .publication-clocks').count(),0);
     await tower.getByRole('button',{name:'Edit Recover encrypted archive (4)',exact:true}).click();
     dialog=page.locator('dialog.execution-dialog');
     await dialog.getByRole('button',{name:'Add recorded shift',exact:true}).click();
     await dialog.getByRole('spinbutton',{name:'Segments',exact:true}).last().fill('2');
     await dialog.getByRole('textbox',{name:'Recorded shift reason',exact:true}).last().fill('Confirmed archive progress');
     await dialog.getByRole('switch',{name:'Activate clock',exact:true}).check();
     await dialog.getByRole('switch',{name:'Publish clock to all players'}).check();
     await dialog.getByRole('button',{name:'Save clock',exact:true}).click();await chooseConfirmation('Publish');
     await dialog.waitFor({state:'detached'});
     assert.equal((await page.evaluate(()=>window.qaRecords())).shared['clock:E01-C02'].text,'2/4');
     await module.getByRole('button',{name:'Close module'}).click();
     await page.locator('.scene-nav select').selectOption('2');
     assert.deepEqual(await page.locator('.story-guide .scene-location-card').evaluateAll(cards=>cards.map(c=>c.dataset.locationId)),['l03']);
     assert.equal(await page.locator('.story-guide .scene-plot-card').count(),0);
     await page.getByRole('button',{name:'Edit Recover encrypted archive (4)',exact:true}).click();
     dialog=page.locator('dialog.execution-dialog');
     await dialog.getByRole('button',{name:'Add recorded shift',exact:true}).click();
     await dialog.getByRole('spinbutton',{name:'Segments',exact:true}).last().fill('2');
     await dialog.getByRole('textbox',{name:'Recorded shift reason',exact:true}).last().fill('Confirmed archive progress');
     await dialog.getByRole('switch',{name:'Activate clock',exact:true}).check();
     await dialog.getByRole('button',{name:'Save clock',exact:true}).click();await chooseConfirmation('Save & publish');
     await dialog.waitFor({state:'detached'});
     const state=await page.evaluate(()=>window.qaRecords());
     assert.equal(state.shared['clock:E01-C02'].text,'4/4');
     assert.equal(state.shared['tracker:scene:E01-C02'].consequences[0].text,'Unlock C001');assert.equal(state.shared['tracker:scene:E01-C02'].shifts.length,2);assert.equal(state.shared['tracker:scene:E01-C02'].shifts[0].reason,'Confirmed archive progress');
     await page.getByText('Triggered: Unlock C001',{exact:true}).waitFor();
     await page.getByRole('button',{name:'Edit Recover encrypted archive (4)',exact:true}).click();
     const trackerDialog=page.getByRole('dialog',{name:'Recover encrypted archive (E01-S03)',exact:true});
     await trackerDialog.getByRole('textbox',{name:'Consequence',exact:true}).fill('The archive is ready.');
     await trackerDialog.getByRole('button',{name:'Save clock',exact:true}).click();await chooseConfirmation('Save & publish');await trackerDialog.waitFor({state:'detached'});
     assert.equal((await page.evaluate(()=>window.qaRecords())).shared['tracker:scene:E01-C02'].consequences[0].text,'The archive is ready.');
     await page.getByRole('button',{name:'Edit Recover encrypted archive (4)',exact:true}).click();
     await trackerDialog.getByRole('switch',{name:'Publish clock to all players'}).uncheck();
     await trackerDialog.getByRole('button',{name:'Save clock',exact:true}).click();await chooseConfirmation('Unpublish');await trackerDialog.waitFor({state:'detached'});
     assert(!('tracker:scene:E01-C02' in (await page.evaluate(()=>window.qaRecords())).shared));
     assert(!('clock:E01-C02' in (await page.evaluate(()=>window.qaRecords())).shared));
     await page.getByRole('button',{name:'Edit Recover encrypted archive (4)',exact:true}).click();
     await trackerDialog.getByRole('switch',{name:'Publish clock to all players'}).check();
     await trackerDialog.getByRole('button',{name:'Save clock',exact:true}).click();await chooseConfirmation('Publish');await trackerDialog.waitFor({state:'detached'});
     assert.equal((await page.evaluate(()=>window.qaRecords())).shared['tracker:scene:E01-C02'].consequences[0].text,'The archive is ready.');
     const sceneClock=page.locator('.story-guide [data-tracker-id="scene:E01-C02"]');
     assert.equal(await sceneClock.locator('.scene-card-art svg').count(),1);
     assert.equal(await sceneClock.locator('.content-view-title').innerText(),'Recover encrypted archive (E01-S03)');
     await sceneClock.getByRole('switch',{name:'Activate Recover encrypted archive (E01-S03)'}).click();await chooseConfirmation('Deactivate');
     await sceneClock.getByRole('switch',{name:'Activate Recover encrypted archive (E01-S03)'}).waitFor();
     await page.waitForFunction(()=>window.qaRecords().private['clock:E01-C02'].ticks===null);
     assert.equal((await page.evaluate(()=>window.qaRecords())).shared['clock:E01-C02'].text,'4/4');
     await sceneClock.getByRole('switch',{name:'Activate Recover encrypted archive (E01-S03)'}).click();await chooseConfirmation('Activate');
     await page.waitForFunction(()=>window.qaRecords().private['clock:E01-C02'].ticks===4);
     await sceneClock.getByRole('button',{name:'GM notes: Recover encrypted archive (E01-S03)'}).click();
     const clockNotes=page.getByRole('dialog',{name:'GM Notes · Recover encrypted archive (E01-S03)'});
     await clockNotes.getByRole('button',{name:'Edit',exact:true}).click();
     await clockNotes.getByRole('textbox',{name:'GM-only information'}).fill('**Study** — Verify the records.\n**Hack** — Access the archive.\n\nSECRET clock note');
     await clockNotes.getByRole('button',{name:'Save GM notes'}).click();
     await clockNotes.locator('.content-view-text strong').filter({hasText:/^Study$/}).waitFor();
     assert.deepEqual(await clockNotes.locator('.content-view-text strong').allTextContents(),['Study','Hack']);
     assert((await clockNotes.locator('.content-view-text').textContent()).includes('Verify the records.\nHack — Access the archive.\n\nSECRET clock note'));
     await clockNotes.getByRole('button',{name:'Close',exact:true}).click();
     assert(!JSON.stringify((await page.evaluate(()=>window.qaRecords())).shared).includes('SECRET clock note'));
     await sceneClock.getByRole('button',{name:'Edit Recover encrypted archive (4)',exact:true}).click();
     assert(await trackerDialog.getByRole('button',{name:'Revert to original'}).isEnabled());
     await trackerDialog.getByRole('button',{name:'Close',exact:true}).click();
     const playerTracks=await page.evaluate(()=>window.qaPlayerTracks());assert(playerTracks.adventure.includes('The archive is ready.'));assert(playerTracks.adventure.includes('Confirmed archive progress'));assert(!playerTracks.adventure.includes('Short by'));assert(!playerTracks.campaign.includes('The archive is ready.'));assert(!playerTracks.campaign.includes('QA faction standing'));assert(playerTracks.factions.includes('QA faction standing'));
     await page.getByRole('button',{name:'Campaign',exact:true}).click();
     const trackerPanel=page.locator('.app-panel').filter({has:page.getByRole('heading',{name:'Clocks',exact:true})});
     const groupFilter=trackerPanel.getByRole('combobox',{name:'Group',exact:true}),publicationFilter=trackerPanel.getByRole('combobox',{name:'Publication',exact:true});
     assert.equal(await groupFilter.inputValue(),'All');assert.equal(await publicationFilter.inputValue(),'All');
     const cards=trackerPanel.locator('[data-tracker-id]'),factionPanel=page.locator('.app-panel').filter({has:page.getByRole('heading',{name:'Factions',exact:true})}),factionCards=factionPanel.locator('[data-tracker-id]');
     assert.deepEqual(await cards.evaluateAll(els=>els.map(e=>e.dataset.trackerId)),['campaign:FC01']);
     assert.deepEqual(await factionCards.evaluateAll(els=>els.map(e=>e.dataset.trackerId)),['faction:F01']);
     assert.deepEqual(await page.locator('.app-panel[data-group="strategy"] > h2').evaluateAll(els=>els.map(e=>e.textContent).filter(t=>['Clocks','Factions','Plots & Rumours'].includes(t))),['Clocks','Factions','Plots & Rumours']);
     assert.equal(await groupFilter.locator('option[value="Factions"]').count(),0);
     await factionPanel.getByRole('combobox',{name:'Publication',exact:true}).selectOption('Published');assert.equal(await factionCards.count(),0);
     await factionPanel.getByRole('combobox',{name:'Publication',exact:true}).selectOption('All');assert.equal(await factionCards.count(),1);
     await publicationFilter.selectOption('Published');assert.equal(await cards.count(),0);
     await publicationFilter.selectOption('Unpublished');assert.equal(await cards.count(),1);
     const campaignCard=trackerPanel.locator('[data-tracker-id="campaign:FC01"]');
     await campaignCard.getByRole('switch',{name:'Publish Campaign objective'}).click();await chooseConfirmation('Publish');
     await campaignCard.waitFor({state:'detached'});
     await publicationFilter.selectOption('Published');await campaignCard.waitFor({state:'visible'});assert.equal(await cards.count(),1);
     await groupFilter.selectOption('Personal quests');assert.equal(await cards.count(),0);
     await groupFilter.selectOption('All');await publicationFilter.selectOption('All');
     assert.equal(await cards.count(),1);
     assert.equal(await trackerPanel.locator('[data-tracker-id^="scene:"]').count(),0);
     assert.equal(await trackerPanel.locator('option[value="Scene clocks"],option[value="System pressure"],option[value="Strategic ratings"]').count(),0);
     assert.equal(await page.getByRole('heading',{name:'System Heat and Wanted Levels',exact:true}).count(),0);
     await plotsPanel.getByRole('combobox',{name:'Scene',exact:true}).selectOption('E01-S03');assert.equal(await plotsPanel.locator('[data-plot-id="C001"]').count(),1);assert.equal(await plotsPanel.locator('[data-plot-id="RUM1"]').count(),0);
     await plotsPanel.getByRole('combobox',{name:'Scene',exact:true}).selectOption('All');
     assert(!JSON.stringify(state.shared).includes('SECRET'));
     await page.screenshot({path:'qa-results/'+prefix+'-execution.png',fullPage:true});
     await page.getByRole('button',{name:'Compendium',exact:true}).click();
     const journal=page.locator('.app-panel').filter({has:page.getByRole('heading',{name:'Compendium',exact:true})}).locator('.journal-material-list');
     assert.equal((await page.evaluate(()=>window.qaLoaded())).filter(x=>x==='roster').length,1);assert(!(await page.evaluate(()=>window.qaLoaded())).includes('crew'));
     const journalEquipment=journal.locator('[data-journal-id="art:sh05"] .scene-equipment-card');
     const journalLocation=journal.locator('[data-journal-id="art:l02"] .scene-location-card');
     const journalCharacter=journal.locator('[data-journal-id="npc:N01"] .scene-character-card');
     await assertView(journalEquipment);await assertView(journalLocation);await assertView(journalCharacter);
     await page.getByRole('button',{name:'Campaign',exact:true}).click();
     const journalPlot=plotsPanel.locator('[data-journal-id="prepared:RUM1"] .scene-plot-card');await assertView(journalPlot);
     await plotsPanel.getByRole('button',{name:'Preview character journal',exact:true}).click();
     const preview=page.getByRole('dialog',{name:'Character journal preview'}),previewList=preview.locator('.journal-material-list');
     await preview.getByRole('combobox',{name:'Preview as'}).waitFor();
     await previewList.getByText('Veteran private lead',{exact:true}).waitFor();
     assert.equal(await previewList.getByText('Defector private lead',{exact:true}).count(),0);
     assert.equal(await previewList.getByText('Dead commander’s codes',{exact:true}).count(),0);
     assert.equal(await previewList.getByText('Port chatter',{exact:true}).count(),1);
     await preview.getByRole('combobox',{name:'Preview as'}).selectOption('PC02');
     assert.equal(await previewList.getByText('Defector private lead',{exact:true}).count(),1);
     assert.equal(await previewList.getByText('Veteran private lead',{exact:true}).count(),0);
     assert.equal(await previewList.getByText('Private clue · Known by The Defector',{exact:true}).count(),1);
     await preview.getByRole('checkbox',{name:'Include sample private clue (not published)'}).check();
     await previewList.getByText('A familiar authentication pattern',{exact:true}).waitFor();
     assert.equal(await previewList.getByText('Sample · Known by The Defector',{exact:true}).count(),1);
     await preview.getByRole('button',{name:'Close',exact:true}).click();await preview.waitFor({state:'detached'});
     assert.equal(await plotsPanel.locator('[data-journal-id="knowledge:event-1:PC01"]').count(),1);
     assert.equal(await plotsPanel.locator('[data-journal-id="knowledge:event-1:PC02"]').count(),1);

     assert(await journalPlot.getByRole('switch').isEnabled());assert.equal(await journalPlot.getByRole('switch').getAttribute('aria-checked'),'true');
     await startEdit(journalPlot);await journalPlot.locator('textarea').fill('Revised port chatter.');
     await journalPlot.getByRole('button',{name:'Save',exact:true}).click();await chooseConfirmation('Save & publish');await assertView(journalPlot);
     assert.equal((await page.evaluate(()=>window.qaRecords())).shared[plotKey].text,'Revised port chatter.');
     assert.equal((await page.evaluate(()=>window.qaJournal())).filter(x=>x.id==='plot:'+plotRef).length,1);

     await page.getByRole('button',{name:'Compendium',exact:true}).click();
     const npcDescriptions=await journal.locator('.scene-character-card .content-view-text').allTextContents();
     assert(npcDescriptions.length>=3&&npcDescriptions.every(t=>t.trim().length>20&&!t.includes('SECRET')),'All character cards have player-safe descriptions');
     assert((await journal.locator('[data-journal-id="npc:N02"] .content-view-text').innerText()).includes('military officer'));
     assert.equal(await journalEquipment.locator('.scene-card-art').evaluate(el=>getComputedStyle(el).borderTopWidth),'0px');
     for(const id of ['sh02','sh03']){
       const ship=journal.locator('[data-journal-id="art:'+id+'"] .scene-equipment-card');
       await assertThumbnail(ship);
       assert((await ship.locator('img').getAttribute('src')).endsWith(id+'-cutout.webp'));
       assert.equal(await ship.locator('.scene-card-art').evaluate(el=>getComputedStyle(el).borderTopWidth),'0px');
     }await assertThumbnail(journalEquipment);await assertThumbnail(journalCharacter);
     assert.equal(await journalEquipment.getByRole('switch').getAttribute('aria-checked'),'true');
     assert(await journalEquipment.getByRole('switch').isDisabled());
     const journalPanel=journal.locator('..'),categoryFilter=journalPanel.getByRole('combobox',{name:'Category',exact:true}),releaseFilter=journalPanel.getByRole('combobox',{name:'Release status',exact:true}),journalSearch=journalPanel.getByRole('searchbox',{name:'Search compendium'}),clearFilters=journalPanel.getByRole('button',{name:'Clear compendium filters'});
     const journalTitles=()=>journal.locator('[data-journal-id] .content-view-title').allTextContents();
     const alphabetical=async()=>{const names=await journalTitles();assert.deepEqual(names,[...names].sort(new Intl.Collator('en',{sensitivity:'base',numeric:true}).compare),'Journal is globally A–Z')};
     await alphabetical();
     await categoryFilter.selectOption('Equipment');
     assert((await journal.locator('[data-journal-id]').count())>1);
     assert.equal(await journal.locator('[data-journal-id]:not([data-journal-category="Equipment"])').count(),0);
     await releaseFilter.selectOption('Published');
     assert.deepEqual(await journalTitles(),['Imperial fighter']);
     await releaseFilter.selectOption('Unpublished');
     assert.equal(await journal.locator('[data-journal-id][data-released="true"]').count(),0);
     assert((await journalTitles()).includes('Republic patrol fighter'));
     await releaseFilter.selectOption('All');
     await journalSearch.fill('IMPERIAL FIGHTER');
     assert.deepEqual(await journalTitles(),['Imperial fighter']);
     await journalSearch.fill('no such journal entry');
     assert.equal(await journal.locator('[data-journal-id]').count(),0);
     assert(await journal.getByText('No matching entries.').isVisible());
     await clearFilters.click();await alphabetical();await assertThumbnail(journalEquipment);await assertThumbnail(journalCharacter);
     assert.equal(await categoryFilter.inputValue(),'All');
     assert.equal(await releaseFilter.inputValue(),'All');
     assert.equal(await journalSearch.inputValue(),'');
     await releaseFilter.selectOption('Private draft');
     assert.equal(await journalEquipment.count(),0,'Identical published copy is not a private draft');
     await clearFilters.click();
     const privateEquipment=journal.locator('[data-journal-id="art:sh04"] .scene-equipment-card');
     await startEdit(privateEquipment);await privateEquipment.locator('textarea').fill('A private patrol fighter revision.');
     await privateEquipment.getByRole('button',{name:'Save',exact:true}).click();await assertView(privateEquipment);
     await page.waitForFunction(()=>document.querySelector('[data-journal-id="art:sh04"]')?.dataset.draft==='true');
     await releaseFilter.selectOption('Private draft');
     assert.equal(await privateEquipment.count(),1);
     assert.equal(await journalEquipment.count(),0);
     await clearFilters.click();

     await startEdit(journalEquipment);await journalEquipment.locator('textarea').fill('Revised fighter description.');
     await journalEquipment.getByRole('button',{name:'Save',exact:true}).click();await chooseConfirmation('Save & publish');
     await assertView(journalEquipment);assert.equal((await page.evaluate(()=>window.qaRecords())).shared['art:E01-S01:sh05'].text,'Revised fighter description.');
     await startEdit(journalEquipment);await journalEquipment.getByRole('textbox',{name:'Title',exact:true}).fill('Aardvark fighter');
     await journalEquipment.getByRole('button',{name:'Save',exact:true}).click();await chooseConfirmation('Save & publish');
     await page.waitForFunction(()=>document.querySelector('[data-group=journal] .journal-material-list [data-journal-id]')?.dataset.journalId==='art:sh05');
     await alphabetical();
     await startEdit(journalEquipment);await journalEquipment.getByRole('textbox',{name:'Title',exact:true}).fill('Imperial fighter');
     await journalEquipment.getByRole('button',{name:'Save',exact:true}).click();await chooseConfirmation('Save & publish');
     await page.waitForFunction(()=>document.querySelector('[data-group=journal] .journal-material-list [data-journal-id]')?.dataset.journalId!=='art:sh05');
     await alphabetical();

     await openNotes(journalEquipment,'Imperial fighter');await notesModal.getByRole('textbox',{name:'GM-only information'}).fill('SECRET fighter notes');await notesModal.getByRole('button',{name:'Save GM notes'}).click();await closeNotes();
     assert.equal((await page.evaluate(()=>window.qaRecords())).private['note:material:location:sh05'],'SECRET fighter notes');
     await page.getByRole('button',{name:'Adventure',exact:true}).click();await page.locator('.scene-nav select').selectOption('0');
     const adventureEquipment=page.locator('.story-guide .scene-equipment-card');await assertView(adventureEquipment);assert.equal(await adventureEquipment.locator('.content-view-text').innerText(),'Revised fighter description.');
     await openNotes(adventureEquipment,'Imperial fighter');assert.equal(await notesModal.getByRole('textbox',{name:'GM-only information'}).inputValue(),'SECRET fighter notes');await closeNotes();
     assert.equal(await page.getByRole('button',{name:'Open episode downtime',exact:true}).count(),0,'No scene venture activation');
     await page.locator('.scene-nav select').selectOption('2');
     const sceneDowntime=page.locator('.story-guide + details');
     assert.equal(await sceneDowntime.locator('summary').innerText(),'Episode resolution');
     if(!await sceneDowntime.evaluate(d=>d.open))await sceneDowntime.locator('summary').click();
     const activate=sceneDowntime.getByRole('button',{name:'Open episode downtime',exact:true});await activate.waitFor({state:'visible'});await activate.click();await chooseConfirmation('Activate');
     await sceneDowntime.getByRole('button',{name:'Downtime opened ✓'}).waitFor({state:'visible'});assert(await sceneDowntime.getByRole('button',{name:'Downtime opened ✓'}).isDisabled());
     await page.getByRole('button',{name:'Ventures',exact:true}).first().click();
     const ventures=page.locator('.app-panel').filter({has:page.getByRole('heading',{name:'Ventures',exact:true})});await ventures.locator('[data-venture-id="V-QA"]').waitFor({state:'visible'});
     await ventures.getByRole('combobox',{name:'Character',exact:true}).selectOption('PC01');assert.equal(await ventures.locator('[data-venture-id]').count(),1);
     await ventures.getByRole('combobox',{name:'Character',exact:true}).selectOption('all');const contract=ventures.locator('[data-venture-id="V-QA"]');
     await contract.getByRole('button',{name:'Start · Veteran',exact:true}).click();await chooseConfirmation('Undertake');await contract.getByText('Veteran · Requested',{exact:true}).waitFor({state:'visible'});assert.equal(await contract.getByRole('button',{name:'Start · Veteran',exact:true}).count(),0);
     await page.getByRole('button',{name:'Campaign',exact:true}).click();
     const privacy=await page.evaluate(()=>window.qaPersonalTrackers());assert(privacy.a.includes('Veteran objective')&&!privacy.a.includes('Other objective'));assert(privacy.b.includes('Other objective')&&!privacy.b.includes('Veteran objective'));
     const personalPanel=page.locator('.app-panel').filter({has:page.getByRole('heading',{name:'Clocks',exact:true})});
     await personalPanel.getByRole('combobox',{name:'Group',exact:true}).selectOption('Personal quests');
     const personalCard=personalPanel.locator('[data-tracker-id="personal:PCLOCK-QA"]');
     await personalCard.getByText('Personal quest · Veteran',{exact:true}).waitFor();assert(await personalCard.getByRole('switch',{name:'Publish Personal objective'}).isDisabled());
     await page.evaluate(()=>window.qaPersonalReady());
     await personalCard.locator('[role="switch"][aria-label="Publish Personal objective"]:not([disabled])').waitFor();
     assert(await personalCard.getByRole('switch',{name:'Activate Personal objective',exact:true}).isEnabled());
     await personalCard.getByRole('button',{name:'Edit Personal objective',exact:true}).click();
     await page.locator('dialog.execution-dialog').getByText('Consequences',{exact:true}).waitFor();
     await page.locator('dialog.execution-dialog').getByRole('button',{name:'Close',exact:true}).click();
     const leverage=await page.evaluate(()=>window.qaPrivateLeverage());
     assert(leverage.survivor.includes('Jessa leverage expires')&&leverage.survivor.includes('Private midpoint'));
     assert(!leverage.survivor.includes('SECRET pending completion')&&!leverage.survivor.includes('LEGACY public leak'));
     assert(!leverage.other.includes('Jessa leverage expires')&&!leverage.other.includes('Private midpoint')&&!leverage.other.includes('LEGACY public leak'));
     const expiry=personalPanel.locator('[data-tracker-id="campaign:FC09"]');
     await expiry.getByText('Personal quest · Survivor',{exact:true}).waitFor();
     await expiry.getByRole('button',{name:'GM notes: Jessa leverage expires'}).click();
     await page.locator('dialog.execution-dialog').getByText('SECRET private advice',{exact:false}).waitFor();
     await page.locator('dialog.execution-dialog').getByRole('button',{name:'Close',exact:true}).click();
     await personalPanel.getByRole('combobox',{name:'Group',exact:true}).selectOption('Campaign clocks');assert.equal(await expiry.count(),0);
     assert.deepEqual(errors,[]);
     console.log('GM publication QA passed: private draft, release, withdrawal, cross-guide state and clock isolation');
   }
   results.push({width,...m});
   await page.close();
 }
}finally{
 await writeFile('qa-results/'+(live?'published':'local')+'-measurements.json',JSON.stringify(results,null,2));
 await browser.close();
}
console.log('Browser QA passed:',results.length,'viewports. Fixture-based; not live authentication.');
