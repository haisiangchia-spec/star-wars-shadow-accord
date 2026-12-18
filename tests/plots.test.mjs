import {test} from 'node:test';
import assert from 'node:assert/strict';
import {plotCatalog,scenePlotItems,plotOriginal,plotPublicCopy,plotReferenceKey,plotRevealKey} from '../plots.mjs';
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
 assert.match(plotOriginal(conclusion).text,/provisional/);
 assert.deepEqual(plotPublicCopy({...clue,...plotOriginal(clue),privateNotes:'secret'}),{kind:'plot',...plotOriginal(clue)});
 assert.equal(plotReferenceKey('C001'),'plot-ref:C001');assert.equal(plotRevealKey('E01-S01','opaque'),'plot:E01-S01:opaque');
});
