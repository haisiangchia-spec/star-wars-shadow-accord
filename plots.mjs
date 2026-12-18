// Scene associations are explicit or grounded in that scene's prepared text.
// A clue supporting a conclusion does NOT make that conclusion available.
const clean=v=>typeof v==='string'?v.trim():'';
export function plotCatalog(pack){
 const map=new Map();
 for(const [type,items] of [['clue',pack.clues],['conclusion',pack.conclusions],['plot',pack.plots],['rumour',pack.rumours],['rumour',pack.rumors]]){
  for(const item of Array.isArray(items)?items:[]){if(item?.id&&!map.has(String(item.id)))map.set(String(item.id),{...item,id:String(item.id),plotType:type})}
 }
 return [...map.values()];
}
export function scenePlotItems(pack,scene,extra=''){
 if(!scene)return [];
 const keys=['plotIds','rumourIds','rumorIds','clueIds','conclusionIds','plots','rumours','rumors','clues','conclusions','investigationIds'];
 const refs=new Set(keys.flatMap(k=>Array.isArray(scene[k])?scene[k]:[scene[k]]).map(v=>typeof v==='object'?v?.id:v).filter(Boolean).map(String));
 const words=[scene.title,scene.player,scene.gm,extra,JSON.stringify(scene.clocks||[]),JSON.stringify(scene.consequences||[])].filter(Boolean).join(' ');
 const tokens=new Set(words.match(/[A-Za-z0-9_-]+/g)||[]);
 return plotCatalog(pack).filter(item=>{
  const scenes=[item.sceneId,item.scene,...(Array.isArray(item.sceneIds)?item.sceneIds:[])];
  return refs.has(item.id)||scenes.includes(scene.id)||tokens.has(item.id)||(clean(item.title).length>=12&&words.toLowerCase().includes(item.title.toLowerCase()));
 });
}
// Never copy source/acquisition guidance, supports, hidden conclusions, or private
// narrative into a draft. The GM reviews these separate public-facing defaults.
const clueCopy=Object.freeze({
 C001:'The orders bear authorization codes attributed to a commander reported dead. The signature and date can be compared against available records.',
 C002:'A shipment manifest lists cargo and routing details that do not appear in the ordinary transfer records.',
 C003:'Contractor delivery records indicate what was transported, by whom, and when. Compare them with other cargo documents.',
 C004:'Buyer credentials identify a commercial representative and the authorization under which they made purchases.',
 C005:'Payment records show the accounts and intermediaries through which a transaction was routed.',
 C006:'Procurement correspondence records requests, negotiations and approvals relating to the acquisition of material.',
 C007:'An engineer has provided testimony concerning technical work and equipment. Assess the account against other evidence.',
 C008:'Fragments of technical schematics describe an unusual hyperdrive design.',
 C009:'An assignment record identifies an engineering contract and the work it covered.',
 C010:'A transfer order records a proposed movement of assets that was rejected rather than executed.',
 C011:'A collection of communications records discussions between military authorities.',
 C012:'An intelligence assessment presents one party’s interpretation of the situation; its claims require independent verification.',
 C013:'A record contains an unfamiliar ledger designation. Its significance is not yet established.',
 C014:'A procurement dossier compiles material requests, shipment information and associated administrative records.',
 C015:'An engineering reference links technical work to a named project.',
 C016:'Inspection records contain discrepancies between their entries and the information available elsewhere.',
 C017:'Written instructions address the handling or restriction of certain information.',
 C018:'A communication record offers evidence of contact between officials.',
 C019:'Fragments of old navigational records describe portions of a route.',
 C020:'Engineering records set out the technical requirements of an unusual hyperdrive.',
 C021:'A proposal outlines an expedition beyond familiar routes.',
 C022:'A communication references a Grand Admiral whose whereabouts are uncertain.',
 C023:'A transmission contains instructions for an expedition.',
 C024:'Briefing material describes the plans and priorities of an Imperial faction.',
 C025:'Navigational records contain coordinates potentially connected to a staging area.',
 C026:'A schedule records the proposed movement of personnel between locations.',
 C027:'Procurement records list maintenance and supply requirements for an expedition.',
 C028:'A mission authorization records the original scope and approval of an earlier operation.',
 C029:'Records identify prisoners and administrative details relating to their detention.',
 C030:'An intelligence report describes an earlier counterintelligence investigation.',
 C031:'A witness has provided an account of events they experienced. Compare this testimony with other evidence.',
 C032:'Transport records document the movement of family members or dependants.'
});
export function plotOriginal(item){
 const title=clean(item.title)||'Untitled '+item.plotType;
 const prepared=clean(item.playerDescription)||clean(item.publicDescription)||clean(item.playerText)||clean(item.player);
 const fallback=item.plotType==='clue'?(clueCopy[item.id]||'Evidence for the crew to examine. Its provenance, authenticity and significance remain open to investigation.'):item.plotType==='conclusion'?'A working interpretation of the available evidence. Treat it as provisional until the crew can corroborate it.':'A lead for the crew to investigate. Its reliability and implications have not yet been established.';
 return {title,text:prepared||fallback};
}
export function plotPublicCopy(value){return {kind:'plot',title:clean(value.title),text:clean(value.text)}}
export const plotReferenceKey=id=>'plot-ref:'+id;
export const plotDraftKey=id=>'draft:plot:'+id;
export const plotRevealKey=(sceneId,ref)=>'plot:'+sceneId+':'+ref;
