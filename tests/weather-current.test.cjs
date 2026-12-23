const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict'),path=require('node:path');
const s=fs.readFileSync(path.join(__dirname,'../index.html'),'utf8');
const range=(a,b)=>{const i=s.indexOf(a),j=s.indexOf(b,i+a.length);assert(i>=0&&j>i);return s.slice(i,j)};
const mockData=new Map(),day={current:{time:'2026-12-23T13:00',temperature_2m:33,apparent_temperature:36,weather_code:0,is_day:1},daily:{temperature_2m_max:[35]},hourly:{time:['2026-12-23T13:00']}};
let loc={lat:-23.55,lon:-46.63,name:'São Paulo'},calls=[];
const c=vm.createContext({console,Date,Math,JSON,Number,String,Array,Object,Symbol,URLSearchParams,AbortController,setTimeout,clearTimeout,setInterval(){},document:{hidden:false,addEventListener(){}},window:{addEventListener(){}},V:{tab:'descanso'},hoursSigned:()=>true,GD:{wx:null,wxAt:0},gdLoc:()=>loc,gdLS:(k,v)=>v===undefined?mockData.get(k):mockData.set(k,v),gdRepaintWx(){},fetch:async u=>{calls.push(u);return{ok:true,json:async()=>day}}});
vm.runInContext(range('const WX=','function gdLoc')+range('const WX_REFRESH=','function gdAnimIn')+range('const WXC=','function wxCurve'),c);
const run=x=>vm.runInContext(x,c);
for(const [n,expect] of [[-2,'freeze'],[6,'cold'],[15,'cool'],[23,'mild'],[29,'warm'],[35,'hot']]){
 assert.equal(run('wxProfile({temperature_2m:20,apparent_temperature:'+n+',weather_code:0,is_day:1}).thermal'),expect);
}
assert(run("wxBlob('rain',false,{temperature_2m:35,apparent_temperature:40,weather_code:65}).includes('wb-umbrella')"));
assert(run("wxBlob('rain',false,{temperature_2m:35,apparent_temperature:40,weather_code:65}).includes('wb-sweat')"));
assert(!run("wxBlob('rain',false,{temperature_2m:35,apparent_temperature:40,weather_code:65}).includes('wb-rays')"));
assert(run("wxBlob('sun',true,{temperature_2m:4,weather_code:0}).includes('wb-coat')"));
assert(run("wxBlob('sun',true,{temperature_2m:4,weather_code:0}).includes('wb-stars')"));
assert(run("wxBlob('storm',true,{temperature_2m:18,weather_code:96,wind_gusts_10m:48}).includes('wb-wind')"));
assert(run("wxBlob('storm',true,{temperature_2m:18,weather_code:96}).includes('wb-snow')"));
assert(run("wxBlob('fog',false,{temperature_2m:15,weather_code:45}).includes('wb-mist')"));
assert.equal(run('wxProfile({temperature_2m:20,weather_code:999}).kind'),'unknown');
(async()=>{await run('gdLoadWx()');assert.equal(calls.length,1);assert(calls[0].includes('timezone=auto'));assert(calls[0].includes('wind_gusts_10m'));await run('gdLoadWx()');assert.equal(calls.length,1);loc={lat:-22.9,lon:-43.17,name:'Rio'};await run('gdLoadWx()');assert.equal(calls.length,2);assert(c.GD.wxKey.includes('-22.900'));await run('gdLoadWx(true)');assert.equal(calls.length,3);console.log('PASS: seis faixas térmicas, precipitação, noite, vento, granizo, neblina, cache, troca de cidade e atualização manual')})().catch(e=>{console.error(e);process.exit(1)});
