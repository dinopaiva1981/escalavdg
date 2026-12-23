const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict'),path=require('node:path');
const src=fs.readFileSync(path.join(__dirname,'../index.html'),'utf8');
const range=(a,b)=>{const i=src.indexOf(a),j=src.indexOf(b,i+a.length);assert(i>=0&&j>i,a);return src.slice(i,j)};
const data=new Map(),seen=[];let now=Date.now();
const c=vm.createContext({console,Date,Math,JSON,Map,Set,Number,Object,Array,String,globalThis:null,crypto:{randomUUID:()=> 'event-'+Math.random()},document:{hidden:false,getElementById:()=>null,querySelectorAll:()=>[],querySelector:()=>null,addEventListener(){}},window:{addEventListener(){}},setTimeout,clearTimeout,setInterval:()=>0,gdLS:(k,v)=>v===undefined?data.get(k):data.set(k,v),pad:n=>String(n).padStart(2,'0'),IC:()=>'',hEsc:s=>String(s),V:{tab:'escala'},S:{people:[{id:'p1',name:'A',home:[1]},{id:'p2',name:'B',home:[1]}],ov:{},cfg:{}},HRS:{profile:{auth_user_id:'test-manager',display_name:'Gestor teste'},notificationRows:[]},hoursSigned:()=>true,toast:x=>seen.push(x),renderNotifications:()=>{},RM:false,gdIcon:()=>'<svg/>',momMyName:()=>'',canManageSchedule:()=>true});
c.globalThis=c;
const script=[
 range('const TMT=','/* ---- sons sintetizados'),
 range('function tmStage','function gdTimerW'),
 range('const LG_MAX=','(function(){const _c=commit;'),
 range('function lgBody','function lgEnrich'),
 range('function gdWeatherAsset','function gdWxWeekW'),
 range('async function notificationsLoad()','function notificationDate(v)'),
].join('\n');
vm.runInContext(script,c);
const run=x=>vm.runInContext(x,c);
assert.equal(run("tmGet().dur"),900);
run("tmSet(t=>{t.dur=300;t.left=300;t.run=true;t.end=Date.now()+300000})");
assert(run("tmLeft()>298 && tmLeft()<=300"));
for(const theme of ['orbe','sol','dial']){
 const markup=run("tmStage({dur:300,theme:'"+theme+"',run:true},150)");
 assert(markup.includes('tm-'+theme));assert(markup.includes('tm-progress'));assert(markup.includes('Em andamento'));assert(markup.includes('--f:0.500'));
}
assert.equal(run('tmFmt(3600)'),'1:00:00');
assert(run("gdWeatherAsset('rain',false).includes('rain.svg')"));
assert(run("gdWeatherAsset('sun',true).includes('clear-night.svg')"));
assert.equal(run("lgMergeLogs([{id:'a',t:'2026-12-23T12:00:00Z'}],[{id:'b',t:'2026-12-23T12:01:00Z'}]).length"),2);
assert.equal(run("lgMergeLogs([{id:'a',t:'2026-12-23T12:00:00Z',m:'old'}],[{id:'a',t:'2026-12-23T12:01:00Z',m:'new'}])[0].m"),'new');
run("var snapshot=lgSnap();S.ov['p1|2026-12-25']='F';S.people[0].home=[2];var changes=lgDiff(snapshot);lgPush({t:new Date().toISOString(),by:lgMe(),uid:'test-manager',m:'Mudança',ch:changes.ch,ps:changes.ps,n:changes.ch.length})");
assert.equal(run('lgList()[0].by'),'Gestor teste');assert.equal(run('lgList()[0].n'),2);assert.equal(run('lgList()[0].ps.join()'),'p1');
run("var after=lgSnap(),logs=lgList().slice();S.ov={};lgHistoryChange(after,logs,'Alteração desfeita')");
assert.equal(run('lgList().length'),2);
assert.equal(run("lgBody({body:'Confira a escala\\nAlterado por Gestor teste',data:{changed_by:'Gestor teste'}})"),'Confira a escala');
assert.equal(run("lgBody({body:'Aviso anterior',data:{}})"),'Aviso anterior');
// Mock API; no actual notifications or users are touched.
let requestCount=0;
c.HRS.client={from(table){assert.equal(table,'notifications');return {select(){return this},order(){return this},limit(){requestCount++;return Promise.resolve({data:[{id:'n1',title:'Sua escala mudou',data:{changed_by:'Gestor teste'},read_at:null}]})}}}};
(async()=>{await run('notificationsLoad()');assert.equal(c.HRS.notificationRows.length,1);assert.equal(c.HRS.notificationRows[0].data.changed_by,'Gestor teste');assert.equal(requestCount,1);await run('notificationsLoad()');assert.equal(seen.length,0);console.log('PASS: timer, três temas, clima, autoria, histórico concorrente, desfazer, carga e deduplicação de avisos')})().catch(e=>{console.error(e);process.exit(1)});
