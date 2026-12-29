const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict');
const src=fs.readFileSync(__dirname+'/../supabase/functions/staff-reset/index.ts','utf8');
let handler,changes=0;
const rows={staff_profiles:[{auth_user_id:'owner',role:'admin_master',is_active:true},{auth_user_id:'01987654-1234-4123-8123-123456789123',role:'collaborator',is_active:true}],staff_login_aliases:[{auth_user_id:'01987654-1234-4123-8123-123456789123',synthetic_email:'sample'}],password_requests:[],notifications:[]};
const db={rpc:async(n,b)=>({data:b.p_login_code==='sample'?'sample':null}),auth:{getUser:async id=>({data:{user:{id}}}),admin:{updateUserById:async id=>{assert.equal(id,'01987654-1234-4123-8123-123456789123');changes++;return {}}}},
from(t){let rowsHere=rows[t],patch;
 return {select(){return this},insert(obj){let a=[obj].flat().map(x=>({id:crypto.randomUUID(),status:'pending',created_at:new Date().toISOString(),...x}));rowsHere.push(...a);rowsHere=a;return this},update(v){patch=v;return this},
 eq(k,v){rowsHere=rowsHere.filter(x=>x[k]===v);return this},gt(k,v){rowsHere=rowsHere.filter(x=>x[k]>v);return this},gte(){return this},lte(k,v){rowsHere=rowsHere.filter(x=>x[k]<=v);return this},in(k,v){rowsHere=rowsHere.filter(x=>v.includes(x[k]));return this},
 maybeSingle(){return {data:rowsHere[0]}},single(){return this.maybeSingle()},then(f){if(patch)rowsHere.forEach(x=>Object.assign(x,patch));f({data:rowsHere,count:rowsHere.length})}}}};
vm.runInNewContext(require('node:module').stripTypeScriptTypes(src.slice(src.indexOf('const MINUTES'))),{crypto,console,TextEncoder,Response,createClient:()=>db,Deno:{env:{get:()=>''},serve:f=>handler=f}});
const call=async(b,id='')=>handler(new Request('https://test.invalid',{method:'POST',body:JSON.stringify(b),headers:{authorization:id?'Bearer '+id:''}}));
(async()=>{
 const request=async()=> (await call({action:'request',login_code:'sample'})).json();
 const r=await request(),approve={action:'approve',id:r.id,number:r.number},finish={action:'finish',...r,password:'sample-password'};
 assert.equal(rows.notifications[0].type,'system');assert.equal(rows.notifications[0].recipient_user_id,'owner');
 assert.equal((await call(approve,'01987654-1234-4123-8123-123456789123')).status,403);assert.equal((await call(finish)).status,409);
 assert.ok((await (await call(approve,'owner')).json()).ok);
 assert.equal((await call({...finish,secret:'wrong'})).status,409);
 assert.equal((await call(finish)).status,200);assert.equal((await call(finish)).status,409);
 const q=await request();assert.equal((await (await call({...approve,id:q.id,number:'00'},'owner')).json()).ok,false);
 assert.equal((await call({...approve,id:q.id,number:q.number},'owner')).status,409);
 const v=await request();rows.password_requests.at(-1).expires_at='2000-01-01';
 assert.equal((await call({...approve,id:v.id,number:v.number},'owner')).status,409);
 assert.equal(changes,1);console.log('PASS staff-reset approval, denial, expiry, secret and reuse');
})().catch(e=>{console.error(e);process.exit(1)});
