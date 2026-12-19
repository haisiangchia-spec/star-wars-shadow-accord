import {test} from 'node:test';
import assert from 'node:assert/strict';
import {validateDirectAwards} from '../trackers.mjs';
import {readFileSync} from 'node:fs';
test('party and personal information both validate',()=>{
 const base={id:'clue',type:'information',info_ref:'vault',title:'Vault lead',text:'A credible route',kind:'rumour'};
 for(const recipient of ['crew','PC01','owner','lead','contributors'])assert.doesNotThrow(()=>validateDirectAwards([{...base,recipient}]));
 assert.throws(()=>validateDirectAwards([{...base,recipient:'unknown'}]));
});
test('linked progress supports signed shifts and valid target types',()=>{
 for(const target of ['campaign:FC01','personal:PCLOCK02','scene:E01-C02'])assert.doesNotThrow(()=>validateDirectAwards([{id:'shift',type:'shift_clock',target,amount:-2}]));
 assert.doesNotThrow(()=>validateDirectAwards([{id:'venture',type:'shift_venture',target:'SQ06',amount:3,recipient:'PC01'}]));
 assert.throws(()=>validateDirectAwards([{id:'venture',type:'shift_venture',target:'SQ06',amount:0,recipient:'PC01'}]));
 assert.throws(()=>validateDirectAwards([{id:'venture',type:'shift_venture',target:'SQ06',amount:3,recipient:'crew'}]));
});
test('shared information and pending linked shifts use separate shared journal and private ledger paths',()=>{
 const sql=readFileSync(new URL('../backend/shared-information-and-linked-shifts.sql',import.meta.url),'utf8');
 assert.match(sql,/shared-information:.*NULL,jsonb_build_object/);
 assert.match(sql,/status','pending'.*source/);
 assert.match(sql,/retry_linked_venture_insert AFTER INSERT/);
 assert.match(sql,/clock_rewards_granted',true,'clock_active',false/);
});
