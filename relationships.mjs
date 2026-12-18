// Stable PC IDs are the keys; names are presentation only.
const protagonistTemplates=Object.freeze({PC01:'Veteran',PC02:'Defector',PC03:'Survivor'});
export function pcSlotLabel(row){
 const id=String(row.id||''),name=String(row.body?.name||'').trim();
 const key=id.replace(/^PC0*(\d+)$/i,(_,n)=>'PC'+n.padStart(2,'0'));
 const template=protagonistTemplates[key]||String(row.body?.template_name||row.body?.archetype||'Character');
 // Reservation is not character confirmation. Stable record keys never change.
 if(row.body?.slot_reserved||!name)return template;
 if(row.body?.concept_id)return name;
 // Previously confirmed/imported named sheets may predate concept_id.
 if(row.owner_id&&!/^The (Veteran|Defector|Survivor)$/i.test(name))return name;
 return template;
}
export function trustLabel(value=0){
 return ({'-2':'−2 · Hostile','-1':'−1 · Distrustful','0':'0 · Neutral','1':'+1 · Friendly','2':'+2 · Trusted'})[value]||'0 · Neutral';
}
export function relationshipValue(rows,npc){
 const row=rows.find(x=>String(x.npc).toUpperCase()===String(npc).toUpperCase());
 return Number.isInteger(row?.trust)&&row.trust>=-2&&row.trust<=2?row.trust:0;
}
