import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
const html=readFileSync(new URL('../cloud.html',import.meta.url),'utf8');
const js=html.slice(html.indexOf('function resolutionAccordion('),html.indexOf('function sceneChapter('));
function fixture(){
 const saved=new Map();
 const collapsible=(parent,title,children,open)=>({open,hidden:false,dataset:{},addEventListener(type,handler){this.toggle=handler},querySelectorAll(){return this.markers||[]}});
 const functions=new Function('collapsible','uiRead','uiWrite',js+';return {resolutionAccordion,syncResolutionAccordion}')(collapsible,(key,fallback)=>saved.has(key)?saved.get(key):fallback,(key,value)=>saved.set(key,value));
 return {...functions,saved}
}
function settle(f,d,status){d.markers=[{dataset:{resolutionContent:status}}];f.syncResolutionAccordion({closest:()=>d})}
test('episode resolution remains reachable even when early scenes have no episode consequences',()=>{
 const f=fixture(),d=f.resolutionAccordion({},'Episode resolution',{},'E01:handoff',false);
 settle(f,d,'no');assert.equal(d.hidden,false);assert.equal(d.open,false);
});
test('prepared resolutions default open and explicit user close persists',()=>{
 const f=fixture(),d=f.resolutionAccordion({},'Episode resolution',{},'E01:handoff',true);
 assert.equal(d.open,true);d.open=false;d.toggle();
 assert.equal(f.resolutionAccordion({},'Episode resolution',{},'E01:handoff',true).open,false);
});
test('empty scene resolution hides but a populated one stays visible',()=>{
 const f=fixture(),d=f.resolutionAccordion({},'Scene resolution',{},'E01-S01:resolution',true);
 assert.equal(d.open,true);settle(f,d,'no');assert.equal(d.hidden,true);settle(f,d,'yes');assert.equal(d.hidden,false);
});
