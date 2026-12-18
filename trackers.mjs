// Tracker presentation and defaults. Authoritative crossing logic runs in SQL.
export const trackerRule=(id,at,direction,text,share=true)=>({id,at,direction,text,share});
export function trackerDefaults(spec){
 const {key,title,min=0,max,description='',completion='',published=false}=spec,group=key.split(':')[0];
 let rules=[];
 if(group==='faction')rules=[[-1,'down','Relations are strained; cooperation may be harder.'],[-2,'down','The faction is hostile and may obstruct the crew.'],[-3,'down','Relations have reached open hostility; expect serious opposition.'],[1,'up','Relations are improving; the faction may offer limited help.'],[2,'up','The faction is friendly and may offer meaningful assistance.'],[3,'up','Relations have reached strong alliance; the faction may support the crew.']].map(([at,dir,text])=>trackerRule((dir==='down'?'hostile':'friendly')+Math.abs(at),at,dir,text));
 else if(group==='heat')rules=[trackerRule('heat4',4,'up','Local attention is increasing. Authorities may scrutinize further activity.'),trackerRule('heat8',8,'up','Heat has filled: Wanted increases where possible and Heat rolls over.')];
 else if(group==='wanted')rules=[trackerRule('wanted1',1,'up','The crew is wanted in this system.'),trackerRule('wanted2',2,'up','Increased enforcement attention makes operating here riskier.'),trackerRule('wanted3',3,'up','The crew faces serious enforcement attention.'),trackerRule('wanted4',4,'up','Maximum Wanted level: major enforcement response is possible; the GM reviews the warship consequence.')];
 else if(group==='reduction')rules=[trackerRule('reduction8',8,'up','Reduction complete: Wanted decreases by one level and the reduction clock resets.')];
 else rules=[trackerRule('completion',max,'up',completion||'The clock is complete. The situation has changed.',true)];
 return {title,min,max,description,published,rules};
}
export function validateTracker(config){
 if(!config.title.trim())throw Error('Enter a player-visible clock title.');
 if(!Number.isInteger(config.min)||!Number.isInteger(config.max)||config.min>=config.max)throw Error('Invalid clock range.');
 const ids=new Set();
 for(const r of config.rules){if(!r.id||ids.has(r.id)||!Number.isInteger(r.at)||r.at<config.min||r.at>config.max||!['up','down'].includes(r.direction)||!r.text.trim())throw Error('Each consequence needs a unique ID, valid threshold and text.');ids.add(r.id)}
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
export function campaignTrackerReveals(reveals){return reveals.filter(x=>x.body?.kind==='tracker'&&!x.id.startsWith('tracker:scene:'))}
export function sceneTrackerReveals(reveals){return new Map(reveals.filter(x=>x.body?.kind==='tracker'&&x.id.startsWith('tracker:scene:')).map(x=>['clock:'+x.id.slice('tracker:scene:'.length),x.body]))}
