import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
const html=readFileSync(new URL('../cloud.html',import.meta.url),'utf8');
const js=html.slice(html.indexOf('const downtimeActivities='),html.indexOf('async function downtimeResolveModal'));
const {downtimeActivities,downtimeModeOptions,downtimeResultText}=new Function(js+';return {downtimeActivities,downtimeModeOptions,downtimeResultText}')();
test('all standard downtime activities selectable',()=>assert.equal(Object.keys(downtimeActivities).length,9));
test('free actions before paid activities, restricted eligibility',()=>{
 const b={abilities:['Air of Respectability','Bailing Wire and Mech-Tape']},c={abilities:['On the Trail']};
 assert.deepEqual(downtimeModeOptions(b,'vice',{remaining:1,cred:3},c),['free']);
 assert.deepEqual(downtimeModeOptions(b,'vice',{remaining:0,cred:3},c),['paid']);
 assert.deepEqual(downtimeModeOptions(b,'acquire_asset',{remaining:0,cred:0,extras:['air']},c),['air']);
 assert.deepEqual(downtimeModeOptions(b,'repair',{remaining:0,cred:0,extras:[]},c),[]);
});
test('training and healing results reflect recorded effects',()=>{
 assert.equal(downtimeResultText({activity:'train',xp_awarded:2,xp_unallocated:7}),'+2 XP · 7 unallocated');
 assert.equal(downtimeResultText({activity:'recover',healed:true}),'All harm cleared');
});
test('lost characters cannot obtain even paid or restricted downtime actions',()=>{
 const body={vice_lost:{active:true},abilities:['Air of Respectability']};
 assert.deepEqual(downtimeModeOptions(body,'acquire_asset',{remaining:1,cred:4,extras:['air']},{}),[]);
 assert.deepEqual(downtimeModeOptions({},'vice',{remaining:0,cred:4,unavailable:true},{}),[]);
});
test('overindulgence receipts show the actual mechanical consequence',()=>{
 assert.equal(downtimeResultText({activity:'vice',stress_recovered:1,overindulgence:true,overindulgence_type:'rash_debt'}),'Stress recovered: 1 · Rash action: +2 crew debt');
 assert.match(downtimeResultText({activity:'vice',stress_recovered:1,overindulgence:true,overindulgence_type:'big_talk',threat_added:2,threat_clock:'FC02'}),/\+2 threat segments/);
 assert.match(downtimeResultText({activity:'vice',stress_recovered:1,overindulgence:true,overindulgence_type:'lost'}),/Lost in vice/);
});
