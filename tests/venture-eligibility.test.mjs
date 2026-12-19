import fs from 'node:fs';
import assert from 'node:assert/strict';
import {validateDirectAwards} from '../trackers.mjs';
const html=fs.readFileSync(new URL('../cloud.html',import.meta.url),'utf8');
const code=[...html.matchAll(/<script(?:\s[^>]*)?>([\s\S]*?)<\/script>/g)].at(-1)[1];
const pack={episodes:[{id:'E01',title:'Adelphi',scenes:[{id:'E01-S01',title:'Briefing'},{id:'E01-S07',title:'Downtime'}]},{id:'E02',title:'Mos Espa',scenes:[{id:'E02-S06',title:'Downtime'}]}],personalClocks:[{id:'PC01-X',title:'Evidence',sheet:'PC01'}]};
class El{
 constructor(tag,text=''){this.tag=tag;this.textContent=text;this.children=[];this.listeners={};this.dataset={};this.classList={add(){}};this.value='';this.checked=false;this.options=[];}
 append(...x){this.children.push(...x)} prepend(...x){this.children.unshift(...x)} replaceChildren(...x){this.children=x} setAttribute(k,v){this[k]=v} addEventListener(k,f){(this.listeners[k]??=[]).push(f)} close(){}
}
const E=(t,v)=>new El(t,v), I=(p,label,type,v='')=>{let l=E('label',label),i=E('input');i.type=type;i.value=v;l.append(i);p.append(l);return i},T=(p,v)=>{let t=E('textarea');t.value=v;p.append(t);return t};
const dropdown=(p,l,v)=>{let s=E('select');s.options=v.map(x=>({value:String(x),textContent:String(x)}));s.value=s.options[0]?.value??'';const n=E('label',l);n.append(s);p.append(n);return s};
const iconButton=(l,_,fn)=>{let b=E('button',l);b.click=fn;return b};
const draftSwitch=(p,l,v)=>{let i=E('input',l);i.checked=v;p.append(i);return i};
const signedResolution=v=>v>0?'+'+v:String(v),ventureAudience=a=>a,ventureSceneName=a=>a,cleanClockGuidance=x=>x;
const B=(t,f)=>{const b=E('button',t);b.click=f;return b};
const helpers=code.slice(code.indexOf('const assetCategories='),code.indexOf('function sheetView('));
const named=code.slice(code.indexOf('function ventureProgramRows('),code.indexOf('function recordVentureProgress('));const shared=code.slice(code.indexOf('function trackerConsequenceEditor('),code.indexOf('async function confirmTrackerSave('));
let dialog, saved, errors=[];const executionDialog=()=>{dialog=E('dialog');const body=E('body');dialog.append(body);return {d:dialog,body}};
const db={rpc:async(_,args)=>{saved=args.p_body;return{data:null}}},cid=()=> 'qa',check=r=>r.data,publicationConfirm=async()=>true,refreshExecutionViews=()=>{};
const sample={title:'Example contract',description:'Recover cargo',kind:'contract',tier:2,days:'One day',risk:'Tier 2',actions:'Rig to recover',gm_notes:'**Rig** — recover salvage.',hub:'Adelphi',audience:'all',scenes:['E01-S07'],condition:'Meet supplier',condition_scene:'E01-S01',clock:{scope:'downtime',size:4,published:true,cred:2,asset:'Spare parts',achievement:'Trusted broker',effects:[{target:'PC01-X',delta:1,title:'Evidence'}]}};
const fn=new Function('validateDirectAwards','B','E','I','T','dropdown','iconButton','draftSwitch','signedResolution','ventureAudience','ventureSceneName','cleanClockGuidance','pack','executionDialog','db','cid','check','publicationConfirm','refreshExecutionViews',helpers+'\n'+named+'\n'+shared+'\nreturn {ventureEditCard,ventureGMNotes,ventureConsequenceRows,ventureEligibilityRows}');
const f=fn(validateDirectAwards,B,E,I,T,dropdown,iconButton,draftSwitch,signedResolution,ventureAudience,ventureSceneName,cleanClockGuidance,pack,executionDialog,db,cid,check,publicationConfirm,refreshExecutionViews);
const flat=x=>[x,...x.children.flatMap(flat)], label=(nodes,name)=>nodes.find(x=>x.tag==='label'&&x.textContent===name)?.children[0];
f.ventureEditCard({id:'test',body:sample,original:structuredClone(sample)},[],false,()=>{});
let nodes=flat(dialog), labels=nodes.map(x=>x.textContent);for(const val of ['Eligibility & programmed shifts','Eligible during downtime','Eligible once condition is fulfilled','Eligible characters','Repeatable','Automatic Cred award · per contributor','Automatic equipment / asset award','Automatic linked clock shift'])assert(labels.includes(val)||nodes.some(x=>x['aria-label']===val),val);
assert(!labels.includes('Venture details'));assert(!labels.includes('Suggested duration'));
assert.equal(nodes.find(x=>x.textContent==='Revert to original').disabled,true);
label(nodes,'Location (optional)').value='Mos Espa';nodes.find(x=>x['aria-label']==='Eligibility condition').value='New condition';const repeat=nodes.find(x=>x['aria-label']==='Repeatable');repeat.checked=false;for(const change of repeat.listeners.change)change();assert(flat(dialog).some(x=>x.tag==='textarea'&&x.value==='Critical: exceptional progress'));
await nodes.find(x=>x.textContent==='Save clock').click();
assert.equal(saved.hub,'Mos Espa');assert.equal(saved.condition,'New condition');assert.equal(saved.clock.scope,'campaign');assert.equal(saved.clock.cred,2);assert.equal(saved.clock.asset,'Spare parts');assert.equal(saved.risk,'Tier 2');assert.deepEqual(saved.scenes,['E01-S07']);assert.equal(saved.clock.effects[0].target,'PC01-X');
const notes=f.ventureGMNotes(sample);assert(notes.includes('Tier 2')&&notes.includes('One day')&&notes.includes('Rig to recover')&&notes.includes('recover salvage'));
assert.deepEqual(f.ventureConsequenceRows(sample.clock,4).map(x=>x.id),['cred','asset','achievement','effect:0']);assert.deepEqual(f.ventureEligibilityRows(sample),[{reference:'E01',reason:'At Adelphi'},{reference:'E01-S01',reason:'Meet supplier'}]);
f.ventureEditCard({id:'test',body:sample,original:structuredClone(sample),latest:{body:{}}},[],false,()=>{});assert.equal(flat(dialog).find(x=>x['aria-label']==='Repeatable').disabled,true);
console.log('PASS: venture eligibility, save/revert initial state, repeatability, typed reward consequences, GM notes, history lock');
