const fs=require('node:fs'),vm=require('node:vm'),{stripTypeScriptTypes}=require('node:module'),assert=require('node:assert/strict');
const src=fs.readFileSync(__dirname+'/../supabase/functions/staff-recovery/index.ts','utf8');
let stored=null,changed=0,handler;
const user={email:'user@example.invalid',id:'abc'};
const auth={getUser:async t=>({data:{user:t==='ok'?user:null}}),signInWithPassword:async ({password})=>({data:{user:password==='test-simulated'?user:null}}),signOut:async()=>{},admin:{getUserById:async()=>({data:{user}}),updateUserById:async()=>{changed++;return{}}}};
const client={auth,rpc:async(n,o)=>({data:o.p_login_code==='code1'?user.email:null}),from(t){return {select(){return this},single(){return{data:{is_active:true}}},eq(k,v){this[k]=v;return this},upsert(v){stored=v;return{}},delete(){this.remove=true;return this},maybeSingle(){const data=stored&&this.digest===stored.digest?stored:null;if(this.remove&&data)stored=null;return{data}}}}};
const ctx=vm.createContext({crypto:require('node:crypto').webcrypto,TextEncoder,Response,createClient:()=>client,Deno:{env:{get:()=> 'fake'},serve:fn=>handler=fn}});
vm.runInContext(stripTypeScriptTypes(src.slice(src.indexOf('const SUPABASE_URL'))),ctx);
const post=(body,t='')=>handler(new Request('https://example.invalid',{method:'POST',headers:{authorization:'Bearer '+t},body:JSON.stringify(body)}));
(async()=>{const issue={action:'issue',password:'test-simulated'};
assert.equal((await post(issue)).status,400);const {key}=await(await post(issue,'ok')).json();assert.equal(key.length,48);assert.notEqual(stored.digest,key);
const b={action:'recover',key,password:'another-simulated',code:'code1'};
assert.equal((await post({...b,code:'wrong'})).status,400);assert.equal((await post(b)).status,200);assert.equal((await post(b)).status,400);assert.equal(changed,1);console.log('PASS: recovery requires verified account, valid personal key and single use')})().catch(e=>{console.error(e);process.exit(1)})
