import {test} from 'node:test';import assert from 'node:assert/strict';
import {pcSlotLabel,trustLabel,relationshipValue} from '../relationships.mjs';
test('stable numbered PC slots retain their label until confirmed',()=>{
 assert.equal(pcSlotLabel({id:'PC01',body:{name:'The Veteran'}}),'PC1');
 assert.equal(pcSlotLabel({id:'PC02',body:{name:'Cassian Vey',slot_reserved:true}}),'PC2');
 assert.equal(pcSlotLabel({id:'PC02',body:{name:'Cassian Vey',concept_id:'vey'}}),'Cassian Vey');
 assert.equal(pcSlotLabel({id:'PC03',body:{name:'The Survivor',concept_id:'tal'}}),'The Survivor');
});
test('relationship ratings default to neutral and validate the existing range',()=>{
 assert.equal(relationshipValue([], 'N01'),0);
 assert.equal(relationshipValue([{npc:'N01',trust:2}],'n01'),2);
 assert.equal(relationshipValue([{npc:'N01',trust:9}],'N01'),0);
 assert.equal(trustLabel(-2),'−2 · Hostile');
});
