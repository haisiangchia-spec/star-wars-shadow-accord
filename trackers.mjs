// Tracker presentation and defaults. Authoritative crossing logic runs in SQL.
export const trackerRule=(id,at,direction,text,share=true)=>({id,at,direction,text,share});
const preparedDirectAwards={"scene:E01-C02":[{"id":"E01-C02-asset","type":"asset","recipient":"crew","asset":{"name":"Recovered shipment archive","description":"The encrypted archive recovered during the investigation.","categories":["permission","effect"],"benefit":"Supports investigation of the records it actually contains.","applicable":"Study, Hack","duration":"permanent"}}],"scene:E02-C05":[{"id":"E02-C05-asset","type":"asset","recipient":"crew","asset":{"name":"Payment routing dossier","description":"Recovered payment routing records.","categories":["effect","permission"],"benefit":"Supports tracing documented transactions and identifying credible connections.","applicable":"Study, Hack","duration":"permanent"}}],"scene:E03-C04":[{"id":"E03-C04-asset","type":"asset","recipient":"crew","asset":{"name":"Propulsion schematics","description":"Recovered experimental propulsion schematics.","categories":["potency","permission"],"benefit":"May support technical research or modification where these schematics apply.","applicable":"Study, Rig","duration":"permanent"}}],"scene:E04-C04":[{"id":"E04-C04-xp","type":"xp","recipient":"crew","amount":1}],"scene:E05-C01":[{"id":"E05-C01-asset","type":"asset","recipient":"crew","asset":{"name":"Agreed access route","description":"The authorization or cover arranged in play.","categories":["permission","position"],"benefit":"Allows access within the actual authorized or covered area; does not override security elsewhere.","applicable":"Sway, Sneak; agreed access","duration":"job"}}],"scene:E06-C02":[{"id":"E06-C02-xp","type":"xp","recipient":"crew","amount":1}],"scene:E07-C01":[{"id":"E07-C01-asset","type":"asset","recipient":"crew","asset":{"name":"Safe harbor arrangement","description":"The temporary refuge or representation secured in play.","categories":["permission","position"],"benefit":"Provides refuge or representation within agreed terms, until used or withdrawn.","applicable":"Consort, Sway; refuge","duration":"standby"}}],"scene:E07-C06":[{"id":"E07-C06-standing","type":"faction","target":"F06","amount":1}],"scene:E08-C06":[{"id":"E08-C06-asset","type":"asset","recipient":"crew","asset":{"name":"Recovered navigation records","description":"The selected copies secured during departure.","categories":["effect","permission"],"benefit":"Supports study and navigation of documented routes.","applicable":"Study, Helm","duration":"permanent"}}],"scene:E09-C03":[{"id":"E09-C03-asset","type":"asset","recipient":"crew","asset":{"name":"Expedition dossier","description":"The recovered portion of the expedition dossier.","categories":["effect","permission"],"benefit":"Supports investigation of documented expedition arrangements.","applicable":"Study, Consort","duration":"permanent"}}],"scene:E10-C07":[{"id":"E10-C07-xp","type":"xp","recipient":"crew","amount":2}],"personal:PCLOCK03":[{"id":"jessa-bargaining-package","type":"information","recipient":"owner","info_ref":"jessa-bargaining-package","title":"Jessa’s bargaining protection","text":"Jessa has assembled sufficient material to negotiate safeguards for herself and consenting colleagues. The details and limits are those agreed in play.","kind":"plot"}],"personal:PCLOCK05":[{"id":"PCLOCK05-protection","type":"asset","recipient":"owner","asset":{"name":"Serris’s protection arrangement","description":"The specific protection Serris agreed to provide.","categories":["permission","position"],"benefit":"May support protection against an accusation or a protected introduction within the agreed limits.","applicable":"Sway, Consort; defined protection","duration":"standby"}}]};
export function trackerDefaults(spec){
 const {key,title,min=0,max,description='',completion='',published=false}=spec,group=key.split(':')[0];
 let rules=[];
 if(group==='faction')rules=[[-1,'down','Relations are strained; cooperation may be harder.'],[-2,'down','The faction is hostile and may obstruct the crew.'],[-3,'down','Relations have reached open hostility; expect serious opposition.'],[1,'up','Relations are improving; the faction may offer limited help.'],[2,'up','The faction is friendly and may offer meaningful assistance.'],[3,'up','Relations have reached strong alliance; the faction may support the crew.']].map(([at,dir,text])=>trackerRule((dir==='down'?'hostile':'friendly')+Math.abs(at),at,dir,text));
 else if(group==='heat')rules=[trackerRule('heat4',4,'up','Local attention is increasing. Authorities may scrutinize further activity.'),trackerRule('heat8',8,'up','Heat has filled: Wanted increases where possible and Heat rolls over.')];
 else if(group==='wanted')rules=[trackerRule('wanted1',1,'up','The crew is wanted in this system.'),trackerRule('wanted2',2,'up','Increased enforcement attention makes operating here riskier.'),trackerRule('wanted3',3,'up','The crew faces serious enforcement attention.'),trackerRule('wanted4',4,'up','Maximum Wanted level: major enforcement response is possible; the GM reviews the warship consequence.')];
 else if(group==='reduction')rules=[trackerRule('reduction8',8,'up','Reduction complete: Wanted decreases by one level and the reduction clock resets.')];
 else rules=spec.rules?.map(r=>({...r,effects:r.effects?.map(e=>({...e}))}))||[trackerRule('completion',max,'up',completion||'The clock is complete. The situation has changed.',true)];
 if(preparedDirectAwards[key])rules=rules.map(r=>r.id==='completion'?{...r,awards:structuredClone(preparedDirectAwards[key])}:r);
 return {title,min,max,description:description||trackerDescription(key,title),published,rules};
}
export function validateDirectAwards(awards=[]){
 const ids=new Set(),types=['asset','xp','cred','faction','relationship','information','activate_quest','activate_clock','unlock_venture','shift_venture','shift_clock'];
 for(const a of awards){
  if(!a.id||ids.has(a.id)||!types.includes(a.type))throw Error('Each direct consequence needs a unique ID and valid type.');ids.add(a.id);
  if(['asset','xp','cred','relationship','information'].includes(a.type)&&!['crew','owner','lead','contributors','PC01','PC02','PC03'].includes(a.recipient))throw Error('Choose a consequence recipient.');
  if(['xp','cred'].includes(a.type)&&(!Number.isInteger(a.amount)||a.amount<1||a.amount>10))throw Error('XP and Cred awards must be 1–10.');
  if(['faction','relationship'].includes(a.type)&&![-2,-1,1,2].includes(a.amount))throw Error('Choose a standing or relationship shift of ±1 or ±2.');
  if(['faction','relationship','activate_quest','activate_clock','unlock_venture','shift_venture','shift_clock'].includes(a.type)&&!String(a.target||'').trim())throw Error('Choose a consequence target.');
  if(['shift_clock','shift_venture'].includes(a.type)&&![-3,-2,-1,1,2,3,5].includes(a.amount))throw Error('Choose a valid signed segment shift.');
  if(a.type==='shift_venture'&&!['owner','lead','PC01','PC02','PC03'].includes(a.recipient))throw Error('Choose a contributor for a shared venture.');
  if(a.type==='shift_clock'&&!/^(campaign|personal|scene):[\w-]+$/.test(a.target))throw Error('Choose a valid target clock.');
  if(a.type==='asset'&&(!a.asset?.name?.trim()||!['permanent','job','single_use','standby'].includes(a.asset.duration)||a.asset.quality!=null&&(!Number.isInteger(a.asset.quality)||a.asset.quality<0||a.asset.quality>20)))throw Error('Enter the asset name, duration and valid optional quality.');
  if(a.type==='information'&&(!a.info_ref?.trim()||!a.title?.trim()||!a.text?.trim()||!['plot','rumour'].includes(a.kind)))throw Error('Information requires a reference, title, description and type.');
 }
 return awards;
}
export function validateTracker(config){
 if(!config.title.trim())throw Error('Enter a player-visible clock title.');
 if(!Number.isInteger(config.min)||!Number.isInteger(config.max)||config.min>=config.max)throw Error('Invalid clock range.');
 const ids=new Set();
 for(const r of config.rules){if(!r.id||ids.has(r.id)||!Number.isInteger(r.at)||r.at<config.min||r.at>config.max||!['up','down'].includes(r.direction)||!r.text.trim())throw Error('Each consequence needs a unique ID, valid threshold and text.');ids.add(r.id);validateDirectAwards(r.awards);const targets=new Set();for(const effect of r.effects||[]){if(!/^(scene|campaign|personal|relationship):[\w-]+$/.test(effect.target)||targets.has(effect.target)||!(effect.action==='activate'&&effect.delta==null&&config.min===0&&/^(campaign|personal):/.test(effect.target)||effect.action==null&&(effect.target.startsWith('relationship:')?(!effect.unfinished&&[-2,-1,1,2].includes(effect.delta)):[-3,-2,-1,1,2,3,5].includes(effect.delta))))throw Error('Each linked clock needs a unique target and valid adjustment.');targets.add(effect.target)}}
 return config;
}
export function trackerGroups(specs,group,search='',publication='All'){
 const q=search.trim().toLowerCase(),title=x=>x.config?.title??x.title,published=x=>!!(x.config?.published??x.published);
 return specs.filter(x=>(group==='All'||x.group===group)
  &&(publication==='All'||(publication==='Published')===published(x))
  &&(!q||[title(x),x.title,x.key,x.context].some(v=>String(v||'').toLowerCase().includes(q))))
  .sort((a,b)=>title(a).localeCompare(title(b),undefined,{sensitivity:'base',numeric:true})||a.key.localeCompare(b.key));
}
export function isStrategyReveal(body){return ['plot','tracker'].includes(body?.kind)}

// Scene tracker records augment their published Adventure clock, never the Campaign list.
export function campaignTrackerReveals(reveals){return reveals.filter(x=>x.body?.kind==='tracker'&&x.id!=='tracker:campaign:FC09'&&!x.id.startsWith('tracker:scene:')&&!x.id.startsWith('tracker:rating:')&&!/^tracker:(heat|wanted|reduction):/.test(x.id))}
export function sceneTrackerReveals(reveals){return new Map(reveals.filter(x=>x.body?.kind==='tracker'&&x.id.startsWith('tracker:scene:')).map(x=>['clock:'+x.id.slice('tracker:scene:'.length),x.body]))}

// Public descriptions contain no GM-only prepared triggers or outcomes.
export function trackerDescription(key,title){
 const normalized=key.replace(/^tracker:/,''),kind=normalized.split(':')[0];
 const campaignDescriptions={
  FC01:'Progress towards preparing the Eye of Sion for its planned expedition.',
  FC02:'The extent of Imperial counterintelligence activity directed at the crew and its associates.',
  FC03:'Efforts to obstruct or suppress the Republic’s investigation.',
  FC04:'The strength and coordination of Sovereignist resistance.',
  FC05:'The accumulation of credible evidence concerning Operation Janus.',
  FC06:'Escalating disruption and insecurity across the frontier.',
  FC07:'The risk of Vale’s hiding place being discovered or compromised.',
  FC08:'Escalating threats to the safety of the Vask settlement.',
  FC09:'The remaining opportunity to use Jessa’s leverage before it expires.',
  FC10:'The growing extent of Rauth’s doubts about Operation Janus.',
  FC11:'Progress towards exposing the Directorate and its activities.',
  FC12:'Progress towards the expedition’s opportunity to depart.',
  FC13:'The consolidation of the Imperial remnants under Thrawn.',
  FC14:'Progress towards the passage of emergency-powers legislation.'
 };
 if(kind==='campaign'&&campaignDescriptions[normalized.split(':')[1]])return campaignDescriptions[normalized.split(':')[1]];
 if(kind==='faction')return 'The crew’s relationship with '+title+', from hostility to alliance.';
 if(kind==='heat')return 'Local attention generated by the crew’s activities.';
 if(kind==='wanted')return 'The level of enforcement attention the crew faces in this system.';
 if(kind==='reduction')return 'Progress towards reducing the crew’s Wanted level in this system.';
 if(kind==='rating')return 'A campaign-wide rating measured from 0 to 5.';
 return 'Tracks progress or escalation in '+title+'. Advance when events in play warrant it.';
}
export function trackerConfig(spec,saved){
 const original=trackerDefaults(spec);
 return saved?{...original,...saved,description:saved.description||original.description}:original;
}
export function trackerContentChanged(value,original){
 const content=x=>({title:x.title.trim(),description:x.description.trim(),rules:(x.rules||[]).map(r=>({id:r.id,at:r.at,direction:r.direction,text:r.text.trim(),share:!!r.share,awards:r.awards||[],effects:(r.effects||[]).map(e=>({target:e.target,delta:e.delta,action:e.action,unfinished:!!e.unfinished}))}))});
 return JSON.stringify(content(value))!==JSON.stringify(content(original));
}
export function restoreTrackerContent(current,original){
 return {...current,title:original.title,description:original.description,rules:original.rules.map(r=>({...r,...(r.awards?{awards:structuredClone(r.awards)}:{}),...(r.effects?{effects:r.effects.map(e=>({...e}))}:{})}))};
}

/** Prepared incoming shifts; repeated scene references to one rule count once. */
export function trackerShiftIndex(pack,rows=[]){
 const records=new Map(rows.map(x=>[x.id,x.body])),index=new Map(),specs=new Map();
 const add=(key,entry)=>{if(!index.has(key))index.set(key,[]);const list=index.get(key);if(!list.some(x=>x.id===entry.id))list.push(entry)};
 const sceneRef=(ep,sc)=>sc?sc.id+' · '+sc.title:ep.id+' · Episode resolution';
 for(const c of pack.factions||[])specs.set('campaign:'+c.id,{...c,reference:'Campaign clock'});
 for(const c of pack.personalClocks||[])specs.set('personal:'+c.id,{...c,reference:'Personal quest'});
 for(const ep of pack.episodes||[]){
  for(const c of ep.clocks||[])specs.set('scene:'+c.id,{...c,reference:ep.id+' · '+ep.title});
  for(const sc of ep.scenes||[]){
   for(const c of sc.clocks||[])specs.set('scene:'+c.id,{...c,reference:sceneRef(ep,sc)});
   for(const [i,r] of (sc.consequences||[]).entries())if(r.clock&&(r.action==='activate'||Number.isInteger(r.delta)&&r.delta!==0)){const id='resolution-action:'+ep.id+':'+sc.id+':rule:'+i;add('scene:'+r.clock,{id,reference:sceneRef(ep,sc),reason:r.condition||r.label,delta:r.delta??0,action:r.action,preActivation:r.preActivation===true,applied:records.has(id)})}
  }
  for(const r of (pack.episodeResolution||[]).find(x=>x.id===ep.id)?.checks||[])if(r.target&&(r.action==='activate'||Number.isInteger(r.delta)&&r.delta!==0)){const id='resolution-action:'+ep.id+':'+r.id;const refs=(r.scenes||[]).map(id=>sceneRef(ep,ep.scenes.find(x=>x.id===id)));add((pack.personalClocks||[]).some(c=>c.id===r.target)?'personal:'+r.target:'campaign:'+r.target,{id,reference:refs.join(' / ')||sceneRef(ep,null),reason:r.condition||r.label,delta:r.delta??0,action:r.action,preActivation:r.preActivation===true,applied:records.has(id)})}
 }
 for(const [id,r] of records)if(id.startsWith('resolution-rule:')&&['scene','campaign','faction','personal'].includes(r.kind)&&(r.action==='activate'||Number.isInteger(r.delta)&&r.delta!==0)){
  const action=id.replace('resolution-rule:','resolution-action:'),ep=pack.episodes?.find(e=>e.id===id.split(':')[1]),sc=ep?.scenes?.find(s=>s.id===r.scene);
  add(r.kind+':'+r.target,{id:action,reference:ep?sceneRef(ep,sc):r.scene||'Episode resolution',reason:r.condition||r.label,delta:r.delta??0,action:r.action,preActivation:r.preActivation===true,applied:records.has(action)});
 }
 for(const [key,spec] of specs){const cfg=records.get('tracker-config:'+key)||spec;for(const r of cfg.rules||[])for(const e of r.effects||[]){if(!e.target||e.target.startsWith('relationship:'))continue;const id='clock-effect:'+key+':'+r.id+':'+e.target;add(e.target,{id,reference:spec.reference,reason:(cfg.title||spec.title)+' · '+r.text,delta:e.delta||0,action:e.action,unfinished:e.unfinished,applied:records.has(id)});}}
 return {index,history:key=>records.get('tracker-shifts:'+key)||[]};
}
export function trackerShiftCoverage(body,planned){
 const remaining=planned.filter(x=>!x.applied).reduce((a,x)=>a+Math.max(0,x.delta||0),0);
 return {remaining,shortfall:Math.max(0,(body.max||0)-(body.value??0)-remaining)};
}
