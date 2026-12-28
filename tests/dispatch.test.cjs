const fs=require('node:fs'),vm=require('node:vm'),{stripTypeScriptTypes}=require('node:module'),assert=require('node:assert/strict');
const src=fs.readFileSync(__dirname+'/../supabase/functions/notification-dispatch/index.ts','utf8');
const alerts=[],entries=[],people=[{id:'p',group:'E',start:'09:00',end:'15:00',name:'Teste'},{id:'x',requiresHours:false}];
const profiles=[{auth_user_id:'c',role:'collaborator',person_id:'p'},{auth_user_id:'m',role:'admin_master'},{auth_user_id:'x',role:'collaborator',person_id:'x'}];
const db={from(table){return {select(){return this},eq(){return this},gte(){return this},lt(){return this},order(){return this},range(){return {data:entries}},in(){return this},or(){return this},limit(){return {data:alerts.slice()}},insert(n){alerts.push({...n,id:alerts.length+1});return{}},delete(){return{in(k,ids){for(let i=alerts.length-1;i>=0;i--)if(ids.includes(alerts[i].id))alerts.splice(i,1);return{}}}}}}};
const c=vm.createContext({db,Intl,Date,console});vm.runInContext(stripTypeScriptTypes(src.slice(src.indexOf('const TZ'),src.indexOf('async function dispatchPush'))),c);
const run=d=>c.ensureReminder({people,ov:{}},profiles,d,800);
(async()=>{await run('2026-12-18');assert.equal(alerts.length,1);await run('2026-12-19');await run('2026-12-19');assert.equal(alerts.length,2);assert(alerts.some(x=>x.data.kind==='hours_late'));assert(alerts.some(x=>x.title.startsWith('Mais de 3')));
for(let i=15;i<=18;i++)entries.push({person_id:'p',work_date:'2026-12-'+i,start_time:'09:00',end_time:'15:00'});
await run('2026-12-19');assert.equal(alerts.length,0);assert.equal(c.actualMinutes([{start_time:'08:00',end_time:'12:00'},{start_time:'10:00',end_time:'13:00'}]),300);console.log('PASS: Cooke, day four, deduplication, exemptions, overlap and cleanup')})().catch(e=>{console.error(e);process.exit(1)})
