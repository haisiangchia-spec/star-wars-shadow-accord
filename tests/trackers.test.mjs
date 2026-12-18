import {test} from 'node:test';
import assert from 'node:assert/strict';
import {trackerDefaults,validateTracker,trackerRule,trackerGroups,isStrategyReveal,campaignTrackerReveals,sceneTrackerReveals} from '../trackers.mjs';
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
 const rows=[{id:'tracker:scene:E01-C01',body},{id:'tracker:campaign:FC01',body:{kind:'tracker'}},{id:'clock:E01-C01',body:{kind:'clock'}}];
 assert.deepEqual(campaignTrackerReveals(rows),[rows[1]]);assert.equal(sceneTrackerReveals(rows).get('clock:E01-C01'),body);
});
