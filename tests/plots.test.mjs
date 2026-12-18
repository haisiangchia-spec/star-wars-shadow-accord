import {test} from 'node:test';
import assert from 'node:assert/strict';
import {plotCatalog,scenePlotItems,plotOriginal,plotPublicCopy,plotReferenceKey,plotRevealKey,previewKnowledge,knowledgeCardKey,samplePrivateKnowledge} from '../plots.mjs';
const pack={clues:[{id:'C001',title:'Authorization codes',source:'Private channel',supports:'R01'},{id:'C002',title:'Shipment manifest',sceneIds:['S02']}],conclusions:[{id:'R01',title:'Military assets redirected'}],rumours:[{id:'RU1',title:'Port chatter',playerDescription:'A freighter is overdue.',gm:'Private source'}],plots:[{id:'P01',title:'An unfamiliar visitor',scene:'S03'}]};
test('only scene-linked plot material is selected, not inferred conclusions',()=>{
 assert.deepEqual(scenePlotItems(pack,{id:'S01',gm:'A check may reveal C001.',rumourIds:['RU1']}).map(x=>x.id),['C001','RU1']);
 assert.deepEqual(scenePlotItems(pack,{id:'S02',gm:'There is no evidence yet.'}).map(x=>x.id),['C002']);
 assert.deepEqual(scenePlotItems(pack,{id:'S03',clocks:[{completion:'Unlock C001'}]}).map(x=>x.id),['C001','P01']);
 assert.deepEqual(scenePlotItems(pack,{id:'S04'},'The shipment manifest is available.').map(x=>x.id),['C002']);
 assert.deepEqual(scenePlotItems(pack,{id:'S05'}),[]);
});
test('public copies expose authored title and text only, never investigation metadata',()=>{
 const items=plotCatalog(pack);const clue=items.find(x=>x.id==='C001'),rumour=items.find(x=>x.id==='RU1'),conclusion=items.find(x=>x.id==='R01');
 assert.deepEqual(plotOriginal(rumour),{title:'Port chatter',text:'A freighter is overdue.'});
 assert(!JSON.stringify(plotOriginal(clue)).includes('Private channel'));
 assert.match(plotOriginal(conclusion).text,/suggest.*remain/);
 assert.deepEqual(plotPublicCopy({...clue,...plotOriginal(clue),privateNotes:'secret'}),{kind:'plot',...plotOriginal(clue)});
 assert.equal(plotReferenceKey('C001'),'plot-ref:C001');assert.equal(plotRevealKey('E01-S01','opaque'),'plot:E01-S01:opaque');
});

test('rumours are populated only for present campaign scenes and never inferred as clues',()=>{
 const p={episodes:[{scenes:[{id:'E01-S01'},{id:'E01-S02'}]}]};
 assert.deepEqual(plotCatalog(p).map(x=>x.id),['RU-ADP-01','RU-KAR-01']);
 assert.deepEqual(scenePlotItems(p,{id:'E01-S01'}).map(x=>x.id),['RU-ADP-01']);
 assert(plotCatalog(p).every(x=>plotOriginal(x).text.length>60));
});
test('character preview includes only matching private knowledge and account-visible reveals',()=>{
 const sheets=[{id:'PC01',owner_id:'u1'},{id:'PC02',owner_id:'u2'},{id:'PC03'}];
 const reveals=[{id:'shared',recipient:null},{id:'one',recipient:'u1'},{id:'two',recipient:'u2'}];
 const knowledge=[{id:'same-event',sheet_id:'PC01'},{id:'same-event',sheet_id:'PC02'}];
 assert.deepEqual(previewKnowledge(reveals,knowledge,sheets[0]),{reveals:reveals.slice(0,2),knowledge:knowledge.slice(0,1)});
 assert.deepEqual(previewKnowledge(reveals,knowledge,sheets[1]),{reveals:[reveals[0],reveals[2]],knowledge:knowledge.slice(1)});
 assert.deepEqual(previewKnowledge(reveals,knowledge,sheets[2]),{reveals:[reveals[0]],knowledge:[]});
 assert.notEqual(knowledgeCardKey(knowledge[0]),knowledgeCardKey(knowledge[1]));
 const sample=samplePrivateKnowledge(sheets[1]);assert(sample.example);assert.equal(sample.sheet_id,'PC02');assert.match(sample.title,/authentication/);
});
