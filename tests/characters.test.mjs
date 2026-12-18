import test from 'node:test';
import assert from 'node:assert/strict';
import {preparedCharacterDescription,visibleCharacterDescription,undisclosedCharacterDescription} from '../characters.mjs';
test('every character in the saved roster has a useful player-safe default',()=>{
 const ids=[...Array.from({length:19},(_,i)=>'N'+String(i+1).padStart(2,'0')),...Array.from({length:14},(_,i)=>'SN'+String(i+1).padStart(2,'0')),...Array.from({length:10},(_,i)=>'CAN'+String(i+1).padStart(2,'0'))];
 const values=ids.map(id=>preparedCharacterDescription({id,gm:'SECRET private information',role:'SECRET hidden role'}));
 assert.equal(new Set(values).size,43);
 assert(values.every(s=>s.length>45&&!s.includes('SECRET')));
});
test('prepared introductions and explicit public descriptions take priority',()=>{
 const n={id:'N01',playerDescription:'Public copy',gm:'Secret'};
 assert.equal(preparedCharacterDescription(n,[{scenes:[{characterIntroductions:{N01:'Scene introduction'}}]}]),'Scene introduction');
 assert.equal(preparedCharacterDescription(n),'Public copy');
 assert(!preparedCharacterDescription({id:'NEW',role:'Secret role',gm:'Secret motive'}).includes('Secret'));
});
test('displaying legacy name-only releases never leaks unreleased preparation',()=>{
 assert.equal(visibleCharacterDescription({npcId:'N01',text:'Edited public text'}),'Edited public text');
 assert.equal(visibleCharacterDescription({npcId:'N01',summary:'Published summary'}),'Published summary');
 assert.equal(visibleCharacterDescription({npcId:'N01',gm:'SECRET'}),undisclosedCharacterDescription);
});
