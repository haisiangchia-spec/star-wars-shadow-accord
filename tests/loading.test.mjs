import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createReadBatcher,createLazyGroups,buildScenePlotIndex} from '../loading.mjs';
test('same-turn reads of same scope batch and deduplicate, missing rows stay undefined',async()=>{
 const calls=[],scope={};
 const reader=createReadBatcher(async(s,ids)=>{calls.push([s,ids]);return ids.filter(x=>x!=='missing').map(id=>({id,body:{id}}))});
 assert.deepEqual(await Promise.all([reader.get(scope,'a'),reader.get(scope,'b'),reader.get(scope,'a'),reader.get(scope,'missing')]),[{id:'a'},{id:'b'},{id:'a'},undefined]);
 assert.deepEqual(calls,[[scope,['a','b','missing']]]);
 await reader.get(scope,'a');assert.equal(calls.length,2,'no stale cache on new read');
});
test('different scopes never share reads; failures reject the affected batch',async()=>{
 const a={},b={},calls=[];const reader=createReadBatcher(async(s,ids)=>{calls.push([s,ids]);if(s===a)throw Error('unavailable');return ids.map(id=>({id,body:s}))});
 const results=await Promise.allSettled([reader.get(a,'same'),reader.get(b,'same')]);assert.equal(results[0].status,'rejected');assert.equal(results[1].value,b);assert.equal(calls.length,2);
});
test('large batches are split to limit query length',async()=>{
 const calls=[];const reader=createReadBatcher(async(_,ids)=>{calls.push(ids);return ids.map(id=>({id,body:id}))},{limit:2});const scope={};
 const values=await Promise.all(['a','b','c','d','e'].map(id=>reader.get(scope,id)));assert.deepEqual(values,['a','b','c','d','e']);assert.deepEqual(calls.map(x=>x.length),[2,2,1]);
});
test('heavy tabs only load when requested and concurrent visits share one load',async()=>{
 const calls=[];let release;const loader=createLazyGroups();loader.register('strategy',()=>{calls.push('strategy');return new Promise(r=>release=r)});loader.register('ship',()=>calls.push('ship'));
 await loader.ensure('adventure');assert.deepEqual(calls,[]);
 const a=loader.ensure('strategy'),b=loader.ensure('strategy');assert.equal(a,b);await Promise.resolve();assert.deepEqual(calls,['strategy']);release();await a;await loader.ensure('strategy');assert.deepEqual(calls,['strategy']);await loader.ensure('ship');assert.deepEqual(calls,['strategy','ship']);
});
test('plot scene associations calculated once per scene, not per clue',()=>{
 const pack={episodes:[{scenes:[{id:'a'},{id:'b'}]}]};let calls=0;
 const index=buildScenePlotIndex(pack,(_,s)=>{calls++;return s.id==='a'?[{id:'clue1'},{id:'clue2'}]:[{id:'clue1'}]});assert.equal(calls,2);assert.deepEqual(index.get('clue1'),['a','b']);assert.deepEqual(index.get('clue2'),['a']);
});
