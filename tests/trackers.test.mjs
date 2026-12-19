import {test} from 'node:test';
import assert from 'node:assert/strict';
import {trackerDefaults,validateTracker,trackerRule,trackerGroups,isStrategyReveal,campaignTrackerReveals,sceneTrackerReveals,trackerConfig,trackerContentChanged,restoreTrackerContent} from '../trackers.mjs';
test('all clock types have same editable threshold shape',()=>{
 for(const key of ['scene:E01-C01','campaign:FC01','rating:GS01','heat:Tatooine','wanted:Tatooine','reduction:Tatooine','faction:F01']){
  const cfg=trackerDefaults({key,title:key,min:key.startsWith('faction:')?-3:0,max:key.startsWith('faction:')?3:key.startsWith('wanted:')?4:8,completion:'Something changes'});
  assert(cfg.rules.length);assert.equal(validateTracker(cfg),cfg);assert(cfg.rules.every(x=>x.share));
 }
});
test('factions use signed both-direction thresholds and system rollover uses 8',()=>{
 const cfg=trackerDefaults({key:'faction:F01',title:'Example',min:-3,max:3});assert.deepEqual(cfg.rules.map(r=>r.at),[-1,-2,-3,1,2,3]);assert.deepEqual(cfg.rules.map(r=>r.direction),['down','down','down','up','up','up']);
 assert.equal(trackerDefaults({key:'heat:Tatooine',title:'Heat',max:8}).rules.at(-1).at,8);
 assert.equal(trackerDefaults({key:'reduction:Tatooine',title:'Reduction',max:8}).rules[0].at,8);
});
test('invalid thresholds and duplicate consequences are rejected',()=>{
 const cfg=trackerDefaults({key:'scene:E01-C01',title:'Clock',min:0,max:6});assert.throws(()=>validateTracker({...cfg,rules:[trackerRule('a',7,'up','Invalid')]}));assert.throws(()=>validateTracker({...cfg,rules:[...cfg.rules,...cfg.rules]}));assert.throws(()=>validateTracker({...cfg,rules:[trackerRule('a',3,'up','')]}));
});
test('strategy content is distinct from adventure material and filterable by group',()=>{
 assert(isStrategyReveal({kind:'plot'}));assert(isStrategyReveal({kind:'tracker'}));assert(!isStrategyReveal({kind:'clock'}));assert(!isStrategyReveal({kind:'npc-profile'}));
 const list=[{key:'a',title:'Heat',group:'System pressure'},{key:'b',title:'Alliance',group:'Factions'}];assert.deepEqual(trackerGroups(list,'Factions'),[list[1]]);assert.deepEqual(trackerGroups(list,'All','heat'),[list[0]]);
});

test('scene tracker consequences belong to their Adventure clock only',()=>{
 const body={kind:'tracker',title:'Scene',consequences:[{text:'A clue is revealed',count:1}]};
 const rows=[{id:'tracker:scene:E01-C01',body},{id:'tracker:campaign:FC01',body:{kind:'tracker'}},{id:'clock:E01-C01',body:{kind:'clock'}},{id:'tracker:rating:GS01',body:{kind:'tracker'}}];
 assert.deepEqual(campaignTrackerReveals(rows),[rows[1]]);assert.equal(sceneTrackerReveals(rows).get('clock:E01-C01'),body);
});

test('tracker publication and group filters combine with search and sort by edited title',()=>{
 const specs=[
  {key:'campaign:z',title:'Zulu',group:'Campaign clocks',config:{title:'Alpha objective',published:true}},
  {key:'faction:a',title:'Alliance',group:'Factions',config:{title:'Zulu faction',published:false}},
  {key:'heat:x',title:'Beta heat',group:'System pressure',published:true},
  {key:'campaign:c',title:'Charlie objective',group:'Campaign clocks'}
 ];
 assert.deepEqual(trackerGroups(specs,'All'),[specs[0],specs[2],specs[3],specs[1]]);
 assert.deepEqual(trackerGroups(specs,'All','','Published'),[specs[0],specs[2]]);
 assert.deepEqual(trackerGroups(specs,'All','','Unpublished'),[specs[3],specs[1]]);
 assert.deepEqual(trackerGroups(specs,'Campaign clocks','objective','Published'),[specs[0]]);
 assert.deepEqual(trackerGroups(specs,'Factions','zulu','Unpublished'),[specs[1]]);
});

test('clock content has a description and reverting does not reset publication',()=>{
 const spec={key:'campaign:FC01',title:'Readiness',min:0,max:8,completion:'Done'};
 const original=trackerDefaults(spec);
 assert(original.description.includes('Eye of Sion'));
 const normalized=trackerConfig(spec,{...original,description:'',published:true});
 assert(!trackerContentChanged(normalized,original));
 const edited={...normalized,title:'Edited',description:'Updated',rules:[trackerRule('custom',2,'up','New')],published:true};
 assert(trackerContentChanged(edited,original));
 const restored=restoreTrackerContent(edited,original);
 assert.equal(restored.published,true);assert(!trackerContentChanged(restored,original));assert.notEqual(restored.rules,original.rules);
});

test('linked shifts participate in tracker validation, change detection and revert',()=>{
 const spec={key:'scene:E01-C02',title:'Recover archive',min:0,max:4};
 const original=trackerDefaults(spec),edited={...original,rules:original.rules.map(r=>({...r,effects:[{target:'scene:E01-C01',delta:1}]}))};
 assert.equal(validateTracker(edited),edited);
 assert(trackerContentChanged(edited,original));
 assert(!trackerContentChanged(restoreTrackerContent(edited,original),original));
 const invalid=effects=>({...edited,rules:edited.rules.map(r=>({...r,effects}))});
 assert.throws(()=>validateTracker(invalid([{target:'campaign:FC02',delta:0}])));
 assert.throws(()=>validateTracker(invalid([{target:'scene:E01-C01',delta:1},{target:'scene:E01-C01',delta:2}])));
 assert.throws(()=>validateTracker(invalid([{target:'unknown',delta:1}])));
});

test('retired Heat, Wanted and reduction reveals never appear in the player Campaign tab',()=>{
 const rows=['campaign:FC02','faction:F01','heat:Tatooine','wanted:Tatooine','reduction:Tatooine'].map(k=>({id:'tracker:'+k,body:{kind:'tracker'}}));
 assert.deepEqual(campaignTrackerReveals(rows),rows.slice(0,2));
});

test('prepared campaign rules survive revert and editable activation effects',()=>{
 const rules=[{...trackerRule('midpoint',4,'up','Pressure rises')},{...trackerRule('completion',8,'up','A crisis begins'),effects:[{target:'campaign:FC14',action:'activate'},{target:'campaign:FC01',delta:-2,unfinished:true}]}];
 const spec={key:'campaign:FC06',title:'Frontier instability',min:0,max:8,rules};
 const original=trackerDefaults(spec);
 assert.equal(validateTracker(original),original);
 assert.deepEqual(original.rules[1].effects,rules[1].effects);
 const changed={...original,rules:original.rules.map(r=>({...r,effects:r.effects?.map(e=>({...e,unfinished:false}))}))};
 assert(trackerContentChanged(changed,original));
 assert(!trackerContentChanged(restoreTrackerContent(changed,original),original));
 assert.notEqual(original.rules[1].effects,rules[1].effects);
});

test('private strategic leverage never appears through its legacy party-wide reveal',()=>{
 const rows=['campaign:FC09','personal:FC09','personal:PCLOCK03','campaign:FC10'].map(k=>({id:'tracker:'+k,body:{kind:'tracker'}}));
 assert.deepEqual(campaignTrackerReveals(rows),rows.slice(1));
});
test('personal quest effects allow own relationship adjustments and linked clock shifts',()=>{
 const spec={key:'personal:PCLOCK05',title:'Protection',min:0,max:8};
 const cfg=trackerDefaults(spec);cfg.rules[0].effects=[{target:'relationship:N01',delta:1},{target:'personal:PCLOCK06',action:'activate'},{target:'campaign:FC10',delta:2}];
 assert.equal(validateTracker(cfg),cfg);
 assert.throws(()=>validateTracker({...cfg,rules:[{...cfg.rules[0],effects:[{target:'relationship:N01',delta:3}]}]}));
 assert.throws(()=>validateTracker({...cfg,rules:[{...cfg.rules[0],effects:[{target:'relationship:N01',action:'activate'}]}]}));
});

test('prepared Adventure clocks retain intermediate consequences and guarded links on revert',()=>{
 const spec={key:'scene:E06-C02',title:'Stabilize essential systems',min:0,max:4,rules:[trackerRule('midpoint',2,'up','Services partly stabilized'),{...trackerRule('completion',4,'up','Services stabilized'),effects:[{target:'scene:E06-C01',delta:-2,unfinished:true}]}]};
 const original=trackerDefaults(spec);
 assert.equal(validateTracker(original),original);
 const edited={...original,rules:[trackerRule('custom',4,'up','Edited')]};
 assert(trackerContentChanged(edited,original));
 assert.deepEqual(restoreTrackerContent(edited,original).rules.map(r=>({...r,effects:r.effects||[]})),original.rules.map(r=>({...r,effects:r.effects||[]})));
});

test('shift coverage counts each one-time rule only once and excludes reductions and activation',async()=>{
 const {trackerShiftIndex,trackerShiftCoverage}=await import('../trackers.mjs');
 const pack={factions:[{id:'FC01',size:8,title:'Campaign'}],episodes:[{id:'E01',title:'Episode',scenes:[{id:'S1',title:'First',clocks:[{id:'C01',size:4,title:'Local',rules:[{id:'done',text:'Done',effects:[{target:'campaign:FC01',delta:2}]}]}],consequences:[{clock:'C01',label:'Action',delta:1}]},{id:'S2',title:'Second'}]}],episodeResolution:[{id:'E01',checks:[{id:'one',target:'FC01',delta:2,scenes:['S1','S2'],condition:'Condition'},{id:'two',target:'FC01',delta:-1,scenes:['S2'],condition:'Reduction'}]}]};
 const {index}=trackerShiftIndex(pack,[{id:'resolution-action:E01:one',body:{}}]);
 const list=index.get('campaign:FC01');assert.equal(list.length,3);assert.equal(list.filter(x=>x.applied).length,1);
 assert.deepEqual(trackerShiftCoverage({max:8,value:2},list),{remaining:2,shortfall:4});
 assert.deepEqual(trackerShiftCoverage({max:4,value:0},index.get('scene:C01')),{remaining:1,shortfall:3});
});

test('activation-only opportunities appear in shifts but do not inflate clock coverage',async()=>{
 const {trackerShiftIndex,trackerShiftCoverage}=await import('../trackers.mjs');
 const pack={factions:[{id:'FC07',title:'Vale',size:4}],episodes:[{id:'E01',title:'Episode',scenes:[{id:'S1',title:'First',clocks:[{id:'C01',size:4,title:'Local'}],consequences:[{clock:'C01',label:'Condition met',delta:0,action:'activate'},{clock:'C01',label:'Progress',delta:1}]}]}],episodeResolution:[{id:'E01',checks:[{id:'activate',target:'FC07',action:'activate',delta:0,scenes:['S1'],condition:'Discovered'}]}]};
 const {index}=trackerShiftIndex(pack);
 assert.equal(index.get('scene:C01')[0].action,'activate');
 assert.equal(index.get('campaign:FC07')[0].reference,'S1 · First');
 assert.deepEqual(trackerShiftCoverage({max:4,value:0},index.get('scene:C01')),{remaining:1,shortfall:3});
 assert.deepEqual(trackerShiftCoverage({max:4,value:0},index.get('campaign:FC07')),{remaining:0,shortfall:4});
});

test('prepared private quest shifts and dormant progress count towards coverage',async()=>{
 const {trackerShiftIndex,trackerShiftCoverage}=await import('../trackers.mjs');
 const pack={factions:[{id:'FC07',size:4,title:'Threat'}],personalClocks:[{id:'PCLOCK02',size:6,title:'Private goal'}],episodes:[{id:'E01',title:'Episode',scenes:[{id:'S1',title:'First',clocks:[{id:'C01',size:4,title:'Local'}],consequences:[{clock:'C01',label:'Preparations',delta:1,preActivation:true}]}]}],episodeResolution:[{id:'E01',checks:[{id:'private',target:'PCLOCK02',delta:2,scenes:['S1'],condition:'A private result'},{id:'staging',target:'FC07',delta:1,preActivation:true,scenes:['S1'],condition:'Early pressure'}]}]};
 const {index}=trackerShiftIndex(pack);
 assert.equal(index.get('scene:C01')[0].preActivation,true);
 assert.equal(index.get('campaign:FC07')[0].preActivation,true);
 assert.equal(index.get('personal:PCLOCK02')[0].delta,2);
 assert.equal(index.has('campaign:PCLOCK02'),false);
 assert.deepEqual(trackerShiftCoverage({max:4,value:0},index.get('campaign:FC07')),{remaining:1,shortfall:3});
});
