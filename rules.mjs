export const groups={Insight:['Doctor','Hack','Rig','Study'],Prowess:['Helm','Scramble','Scrap','Skulk'],Resolve:['Attune','Command','Consort','Sway']};
export const actions=Object.values(groups).flat();
export function rating(sheet,action){const a=sheet.actions||{};const v=a[action]??a[action.toLowerCase()]??0;return Number.isInteger(v)&&v>=0&&v<=3?v:0}
export function attribute(sheet,name){if(!groups[name])throw Error('Unknown attribute');return groups[name].filter(a=>rating(sheet,a)>0).length}
export function roll(n,rng=Math.random){if(!Number.isInteger(n)||n<0||n>12)throw Error('Dice pool must be 0–12');const dice=Array.from({length:n||2},()=>1+Math.floor(rng()*6));const result=n?Math.max(...dice):Math.min(...dice);return {dice,result,critical:n>0&&dice.filter(d=>d===6).length>=2,outcome:n>0&&dice.filter(d=>d===6).length>=2?'Critical':result===6?'6':result>=4?'4–5':'1–3'}}
export function resistance(n,rng){const r=roll(n,rng);return {...r,stress:r.critical?-1:6-r.result}}
export function progress(effect){if(!['Limited','Standard','Great'].includes(effect))throw Error('Unknown effect');return {Limited:1,Standard:2,Great:3}[effect]}
export function stressChange(sheet,delta){if(!Number.isInteger(delta))throw Error('Invalid stress change');const stress=Math.max(0,(Number(sheet.stress)||0)+delta);if(stress>=9)throw Error('Trauma threshold reached: GM must resolve trauma and removal from current conflict manually');return {...sheet,stress}}
export function normalize(sheet){const out={...sheet};for(const [k,max] of Object.entries({stress:8,trauma:4,cred:4,xp:100,stash:40})){const v=Number(out[k]??0);if(!Number.isInteger(v)||v<0||v>max)throw Error(k+' must be 0–'+max);out[k]=v}return out}
export function upkeep(ship){const keys=['engines','hull','comms','weapons','quality'];return Math.floor(keys.reduce((a,k)=>a+(Number(ship[k]??0)||0),0)/4)}
