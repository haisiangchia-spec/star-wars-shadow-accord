// Stable PC IDs are the keys; names are presentation only.
export function pcSlotLabel(row){
 const id=String(row.id||''),name=String(row.body?.name||'').trim();
 const label=id.replace(/^PC0*(\d+)$/i,'PC$1');
 if(row.body?.slot_reserved||!name)return label;
 if(!row.body?.concept_id&&['The Veteran','The Defector','The Survivor'].includes(name))return label;
 return name;
}
export function trustLabel(value=0){
 return ({'-2':'−2 · Hostile','-1':'−1 · Distrustful','0':'0 · Neutral','1':'+1 · Friendly','2':'+2 · Trusted'})[value]||'0 · Neutral';
}
export function relationshipValue(rows,npc){
 const row=rows.find(x=>String(x.npc).toUpperCase()===String(npc).toUpperCase());
 return Number.isInteger(row?.trust)&&row.trust>=-2&&row.trust<=2?row.trust:0;
}
