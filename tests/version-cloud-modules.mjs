import {readFile,writeFile} from 'node:fs/promises';
import {createHash} from 'node:crypto';
const html=await readFile('cloud.html','utf8');
const re=/from '\.\/([^'?]+\.mjs)(?:\?v=([^']+))?';/g;
let result=html;
for(const match of html.matchAll(re)){
 const bytes=await readFile(match[1]);
 const version=createHash('sha1').update('blob '+bytes.length+'\0').update(bytes).digest('hex').slice(0,12);
 result=result.replace(match[0],"from './"+match[1]+"?v="+version+"';");
}
if(result!==html){await writeFile('cloud.html',result);console.log('Updated cloud module versions')}else console.log('Cloud module versions are up to date');
