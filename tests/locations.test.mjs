import test from 'node:test';
import assert from 'node:assert/strict';
import {existsSync,readFileSync} from 'node:fs';
import {illustrations,illustrationAsset,equipmentIds,illustrationCategory,sceneEquipmentIds,sceneLocationIds,locationRevealKeys,withIllustrationDetails} from '../locations.mjs';

test('every illustrated subject has a short public-facing description and image',()=>{
 for(const [id,[title,text]] of Object.entries(illustrations)){
  assert(title.length>0&&text.length>50&&text.length<190,id);
  assert(existsSync(new URL('../assets/illustrations/'+id+'.webp',import.meta.url)),id);
 }
});
test('scene locations are curated; multiple cards, empty scenes and no overview',()=>{
 assert.deepEqual(sceneLocationIds({id:'E01-S01'}),['l01','l02']);
 assert.deepEqual(sceneLocationIds({id:'E01-S05'}),['l04']);
 assert.deepEqual(sceneLocationIds({id:'E02-S02'}),['l06','l07']);
 assert.deepEqual(sceneLocationIds({id:'E02-S05'}),[]);
 assert.deepEqual(sceneLocationIds({id:'E07-S01'}),[]);
 assert.deepEqual(sceneLocationIds(null),[]);
});
test('private explicit scene assignments override defaults; only valid location IDs',()=>{
 assert.deepEqual(sceneLocationIds({id:'E01-S01',locationIllustrationIds:['in01','in01','h02','sh01','unknown']}),['in01','h02']);
 assert.deepEqual(sceneLocationIds({id:'E01-S01',locationIllustrationIds:[]}),[]);
});
test('one independent reveal key per scene/location with backward compatible matching',()=>{
 const scene={id:'E01-S01'},ep={id:'E01',scenes:[scene]};
 assert.deepEqual(locationRevealKeys(ep,scene,'l01'),['art:E01-S01:l01','art:E01-S01','art:episode:E01']);
 assert.deepEqual(locationRevealKeys(ep,scene,'l02'),['art:E01-S01:l02','art:E01-S01']);
});
test('legacy released art gains its actual location title and description; custom copy preserved',()=>{
 const body=withIllustrationDetails({illustrationId:'l03',title:'Arrival',text:''});
 assert.equal(body.title,'Karthos depot');
 assert(body.text.includes('canyons'));
 assert.equal(withIllustrationDetails({illustrationId:'l03',text:'Custom clue'}).text,'Custom clue');
});

test('edited location title and public description are retained on publication',()=>{
 const body=withIllustrationDetails({illustrationId:'l03',locationProfile:true,title:'Depot entrance',text:'Revised public description.'});
 assert.equal(body.title,'Depot entrance');
 assert.equal(body.text,'Revised public description.');
});

test('equipment is separate from actual locations, including legacy scene assignments',()=>{
 assert.equal(illustrationCategory('sh05'),'Equipment');
 assert.equal(illustrationCategory('in01'),'Locations');
 assert.equal(illustrationCategory('l19'),'Locations');
 assert.deepEqual(sceneEquipmentIds({id:'E01-S01',locationIllustrationIds:['l01','sh05','sh05','unknown']}),['sh05']);
 assert.deepEqual(sceneEquipmentIds({player:'A TIE fighter passes nearby.'}),['sh05']);
 assert.deepEqual(sceneEquipmentIds({player:'A TIE fighter passes nearby.',equipmentIllustrationIds:[]}),[]);
 assert.deepEqual(sceneEquipmentIds({equipmentIllustrationIds:['sh04','l01']}),['sh04']);
});

test('all equipment card artwork has an actual WebP alpha channel',()=>{
 for(const id of equipmentIds){
  const bytes=readFileSync(new URL('../'+illustrationAsset(id),import.meta.url));
  assert.equal(bytes.toString('ascii',12,16),'VP8X',id);
  assert(bytes[20]&0x10,'Expected alpha channel: '+id);
 }
});
