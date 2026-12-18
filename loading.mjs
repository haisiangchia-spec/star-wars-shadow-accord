// Coalesce same-turn reads for one client/campaign/table without caching across
// turns. Mutation/conflict checks always get a fresh database snapshot.
export function createReadBatcher(fetchRows,{limit=40,schedule=queueMicrotask}={}){
 let pending=new Map();
 function get(scope,id){
  return new Promise((resolve,reject)=>{
   let batch=pending.get(scope);
   if(!batch){
    batch=new Map();pending.set(scope,batch);
    schedule(async()=>{
     pending.delete(scope);
     const ids=[...batch.keys()];
     await Promise.all(Array.from({length:Math.ceil(ids.length/limit)},async(_,i)=>{
      const group=ids.slice(i*limit,(i+1)*limit);
      try{
       const rows=await fetchRows(scope,group),byId=new Map(rows.map(r=>[r.id,r.body]));
       for(const key of group)for(const waiter of batch.get(key))waiter.resolve(byId.get(key));
      }catch(error){for(const key of group)for(const waiter of batch.get(key))waiter.reject(error)}
     }));
    });
   }
   if(!batch.has(id))batch.set(id,[]);
   batch.get(id).push({resolve,reject});
  });
 }
 return {get};
}
// Per-home loader; only starting a requested group can start its tasks.
// The caller replaces the loader when the campaign/session changes.
export function createLazyGroups({onError=()=>{}}={}){
 const tasks=new Map(),started=new Map();
 function register(key,load){tasks.set(key,load)}
 function ensure(key){
  if(!tasks.has(key))return Promise.resolve();
  if(started.has(key))return started.get(key);
  const work=Promise.resolve().then(tasks.get(key)).catch(error=>{onError(error,key);throw error});
  started.set(key,work);return work;
 }
 return {register,ensure,hasStarted:key=>started.has(key)};
}
export function buildScenePlotIndex(pack,match){
 const map=new Map();
 for(const ep of pack.episodes||[])for(const scene of ep.scenes||[])for(const item of match(ep,scene)){
  if(!map.has(item.id))map.set(item.id,[]);
  map.get(item.id).push(scene.id);
 }
 return map;
}
