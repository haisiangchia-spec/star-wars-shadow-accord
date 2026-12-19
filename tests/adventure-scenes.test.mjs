import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
const html=readFileSync(new URL('../cloud.html',import.meta.url),'utf8');
const cut=(a,b)=>html.slice(html.indexOf(a),html.indexOf(b));
const steps=new Function(cut('function adventureSteps(','async function confirmSceneStart(')+';return adventureSteps')();
const pages=new Function(cut('function openedAdventurePages(','function renderPlayerAdventure(')+';return openedAdventurePages')();
test('intro and resolution are real endpoints of the scene selector',()=>{
 const ep={scenes:[{id:'E01-S01',title:'First'},{id:'E01-S02',title:'Second'}]};
 assert.deepEqual(steps(ep).map(s=>s.key),['intro','E01-S01','E01-S02','resolution']);
 assert.deepEqual(steps(ep).map(s=>s.order),[0,1,2,3]);
});
test('player scene choices come solely from explicit public start markers',()=>{
 const rows=[{body:{kind:'scene',episode:'E01',order:2,title:'Prepublished but unopened'}},{body:{kind:'adventure-scene-start',episode:'E01',order:1,title:'First',scene:'E01-S01'}},{body:{kind:'adventure-scene-start',episode:'E01',order:0,title:'Episode introduction',scene:'intro'}}];
 assert.deepEqual(pages(rows).map(x=>x.order),[0,1]);
 assert.deepEqual(pages(rows.slice(0,1)),[]);
});
