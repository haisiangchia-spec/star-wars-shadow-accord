// Scene associations are explicit or grounded in that scene's prepared text.
// A clue supporting a conclusion does NOT make that conclusion available.
const clean=v=>typeof v==='string'?v.trim():'';
// Optional, unverified local chatter. These are offered only in their own scenes.
const preparedRumours=[
 {id:'RU-ADP-01',scene:'E01-S01',title:'Missing Imperial stockpiles',playerDescription:'Pilots around Adelphi have been talking about surplus Imperial cargo that never appeared on the expected recovery lists. No one agrees where it went.'},
 {id:'RU-KAR-01',scene:'E01-S02',title:'An inhabited outpost',playerDescription:'There are stories of forgotten Imperial installations still running on reserve power, with stranded crews making do with whatever supplies they have.'},
 {id:'RU-KAR-02',scene:'E01-S05',title:'Supplies running low',playerDescription:'Travellers say the forgotten depot has been relying on makeshift repairs and dwindling supplies. Someone may need help more urgently than they need a buyer.'},
 {id:'RU-KAR-03',scene:'E01-S06',title:'Competing salvage crews',playerDescription:'Word among independent salvagers is that more than one contractor is looking for valuable power regulators. A deal may be possible before the cargo changes hands.'},
 {id:'RU-ADP-02',scene:'E01-S07',title:'Two ways forward',playerDescription:'Surplus dealers on Tatooine and wreck contractors on Jakku are said to handle equipment like that recovered on Karthos. Neither lead is confirmed.'},
 {id:'RU-MOS-01',scene:'E02-S02',title:'Garage chatter',playerDescription:'Mos Espa mechanics have noticed unusual interest in older military control hardware. Some buyers seem willing to outbid ordinary salvage customers.'},
 {id:'RU-MOS-02',scene:'E02-S03',title:'The discreet buyer',playerDescription:'Auction guests whisper that a well-funded customer is interested in more than a single shipment. It is unclear who is paying or what the parts are for.'},
 {id:'RU-MOS-03',scene:'E02-S04',title:'Unwelcome trafficking',playerDescription:'Local traders say the authorities are taking a closer interest in unauthorized cargo deals. Discretion may matter more than a convincing story.'},
 {id:'RU-MOS-04',scene:'E02-S05',title:'Cargo on the move',playerDescription:'Freight handlers say several valuable lots are being moved promptly after settlement. Following the paperwork may be easier than following the cargo.'}
];
const conclusionCopy={
 R01:'The shipment and authorization discrepancies suggest that military assets were redirected outside their expected chain of custody. The identities of those responsible remain to be established.',
 R02:'Commercial credentials and payments suggest that apparently legitimate businesses participated in acquiring or moving military equipment. Their degree of knowledge and responsibility remains uncertain.',
 R03:'The technical fragments and testimony suggest a propulsion undertaking beyond conventional salvage or routine ship repair. Its intended scale and purpose need corroboration.',
 R04:'Orders and communications suggest that Imperial authorities do not share a single strategy. Competing priorities may explain contradictory procurement and transfer decisions.',
 R05:'Several records may refer to the same project under a common designation. The name alone does not establish its scope, leadership or objective.',
 R06:'Discrepancies in inspection and information-handling records suggest that someone may have obstructed scrutiny within Republic institutions. This does not establish a government-wide policy.',
 R07:'Navigation fragments and propulsion requirements may point beyond conventional galactic routes. Whether such a journey is possible or authorized remains uncertain.',
 R08:'The intercepted references suggest a possible intended beneficiary of the proposed expedition. The identity, location and intentions require corroboration.',
 R09:'Coordinates, personnel movements and maintenance records may together indicate a staging site and its outstanding requirements. Readiness has not been established.',
 R10:'The authorization, detention and witness records offer different perspectives on the earlier Karthos operation. Reconstruct the sequence and distinguish documented events from assumptions.'
};
// Exact sheet scope for read-only GM preview. Never include other sheets' notes.
export function previewKnowledge(reveals,knowledge,sheet){
 return {reveals:reveals.filter(r=>r.recipient==null||(sheet.owner_id&&r.recipient===sheet.owner_id)),knowledge:knowledge.filter(k=>k.sheet_id===sheet.id)};
}
export const knowledgeCardKey=k=>'knowledge:'+k.id+':'+k.sheet_id;
export function samplePrivateKnowledge(sheet){
 const samples={PC01:['A familiar insignia','You recognize the insignia on an old supply container from your service days, but cannot yet place the unit.'],PC02:['A familiar authentication pattern','The authentication format reminds you of procedures you encountered before. It is a lead, not proof of who issued the orders.'],PC03:['A familiar maker’s mark','A faint manufacturer’s mark reminds you of equipment you have encountered before. It does not establish who handled this shipment.']};
 const [title,description]=samples[sheet.id]||['A private observation','You notice a detail that the rest of the crew has not yet seen. Its significance is uncertain.'];
 return {id:'preview-example',sheet_id:sheet.id,title,description,kind:'note',day:0,document_style:'plain',example:true};
}
export function plotCatalog(pack){
 const map=new Map();
 for(const [type,items] of [['clue',pack.clues],['conclusion',pack.conclusions],['plot',pack.plots],['rumour',pack.rumours],['rumour',pack.rumors]]){
  for(const item of Array.isArray(items)?items:[]){if(item?.id&&!map.has(String(item.id)))map.set(String(item.id),{...item,id:String(item.id),plotType:type})}
 }
 for(const item of preparedRumours)if(!map.has(item.id)&&(pack.episodes||[]).some(ep=>ep.scenes?.some(sc=>sc.id===item.scene)))map.set(item.id,{...item,plotType:'rumour'});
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
 C001:'The incoming orders bear Commander Halvek’s authorization, although he was reportedly killed seven months earlier. The signature, issue date and routing header can be checked against the surviving official records.',
 C002:'The depot manifest lists power regulators, synchronization components, communications equipment and energy storage that are absent from the central inventory. The paperwork points toward Tatooine and a contractor lead on Jakku.',
 C003:'Salvage delivery records list contracted cargo, its dispatch and the parties involved in the transfer. Cross-check them with the depot manifest to establish which equipment actually changed hands.',
 C004:'The buyer credentials identify a commercial representative purchasing military surplus under corporate authorization. The registration and transaction references can be traced through legitimate Corellian commerce.',
 C005:'Auction settlement records show payments routed through commercial accounts and broker intermediaries. Compare the transaction references with buyer credentials to follow the funding chain.',
 C006:'Procurement correspondence concerns specific hardware, including synchronization equipment, and the negotiations or approvals required to obtain it. Compare the requests with the cargo and payment records.',
 C007:'An engineer’s account describes work on specialized propulsion equipment and the technical expertise required to complete it. Compare the testimony with surviving design and assignment records.',
 C008:'Recovered schematic fragments depict a nonstandard hyperdrive configuration and its synchronization systems. Missing sections mean its complete design and operating range cannot yet be reconstructed.',
 C009:'An engineering assignment lists Jessa as part of contracted technical work. The assignment establishes a professional connection, not where she is now or whether she completed the work.',
 C010:'An asset-transfer request was formally rejected. Its proposed destination and the rejection authorizations can be compared with other military communications to identify conflicting interests.',
 C011:'Communications between Imperial authorities concern the allocation of resources and differing priorities. The messages can be compared with actual movements to determine which requests were carried out.',
 C012:'An intelligence assessment describes competing Imperial interests from a rival perspective. Distinguish its reported observations from its assessments of motives and independently verify both.',
 C013:'A corporate accounting reference uses the designation Black Ledger. It may identify a separate set of transactions or a restricted account; the designation alone does not show what it funds.',
 C014:'A procurement dossier brings together component requisitions, shipment references and administrative approvals. Cross-referencing its entries may connect transactions previously treated as separate.',
 C015:'An engineering reference attaches technical work to a project designation. Compare the reference with requisitions and contracts before determining whether they describe the same undertaking.',
 C016:'Inspection records differ from the supporting documentation on file. Examine the amendments, dates and approval chain to establish whether the changes are clerical, deliberate or authorized.',
 C017:'Instructions direct the restriction or handling of particular information. Their distribution and authorization trail may show who knew about the restriction and how widely it was applied.',
 C018:'A recorded communication documents contact with a Directorate source. Its content, context and authentication need to be checked before drawing conclusions about what the officials agreed.',
 C019:'Ancient navigation fragments preserve portions of a route rather than a complete set of usable coordinates. The missing links need to be matched against independent astronomical or navigation records.',
 C020:'Engineering requirements specify the power, synchronization and maintenance demands of an unusual hyperdrive. The specifications indicate what would be needed, not whether a working system has been assembled.',
 C021:'An expedition proposal describes travel beyond established galactic routes, together with the resources and technical work it would demand. A proposal is not evidence that the journey has begun.',
 C022:'An Imperial communication refers to an absent Grand Admiral. The reference may clarify an intended objective, but does not by itself establish his location or current status.',
 C023:'An intercepted transmission contains instructions associated with Morgan’s expedition. Compare its directives with navigation and logistics records to determine which preparations are confirmed.',
 C024:'A restorationist briefing sets out one faction’s objectives and priorities. It records what its authors intend, not necessarily what other Imperial authorities support or what has already occurred.',
 C025:'Navigation records identify coordinates that may correspond to an expedition staging point. Compare them with cargo and personnel schedules before treating the site as active.',
 C026:'A personnel transfer schedule lists planned movements and assignments. Check corresponding arrival or departure records to determine which transfers actually happened.',
 C027:'Maintenance and supply requisitions identify the equipment, spare components and support needed for an expedition. Outstanding requirements may distinguish logistical preparation from operational readiness.',
 C028:'An original Rebel mission authorization records the earlier operation’s approved objectives and authority. Compare it with the accounts of what actually happened on Karthos.',
 C029:'Imperial detention records contain prisoner identifiers and administrative entries. Compare them against independent testimony and transport records to reconstruct individual outcomes.',
 C030:'A counterintelligence report records the findings and interpretations of an earlier investigation. Its claims should be distinguished from verified actions and checked against contemporaneous records.',
 C031:'A survivor’s testimony describes events they personally experienced during the earlier operation. Separate firsthand observations from later information and compare their account with the written records.',
 C032:'Family transport records list movements of dependants and associated administrative references. The entries may help establish destinations and timelines, but do not establish anyone’s present whereabouts.'
});
export function plotOriginal(item){
 const title=clean(item.title)||'Untitled '+item.plotType;
 const prepared=clean(item.playerDescription)||clean(item.publicDescription)||clean(item.playerText)||clean(item.player);
 const fallback=item.plotType==='clue'?(clueCopy[item.id]||'Evidence for the crew to examine. Its provenance, authenticity and significance remain open to investigation.'):item.plotType==='conclusion'?(conclusionCopy[item.id]||'A working interpretation of the available evidence. Treat it as provisional until the crew can corroborate it.'):'A lead for the crew to investigate. Its reliability and implications have not yet been established.';
 return {title,text:prepared||fallback};
}
export function plotPublicCopy(value){return {kind:'plot',title:clean(value.title),text:clean(value.text)}}
export const plotReferenceKey=id=>'plot-ref:'+id;
export const plotDraftKey=id=>'draft:plot:'+id;
export const plotRevealKey=(sceneId,ref)=>'plot:'+sceneId+':'+ref;
