const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const s=fs.readFileSync(path.join(__dirname,'../index.html'),'utf8');
const begin=s.indexOf('function tmStage(t,left)'),end=s.indexOf('const TMART=',begin);
const vmc=vm.createContext({Math,tmFmt:()=> '05:00'});vm.runInContext(s.slice(begin,end),vmc);
const ops=[];
const dummyGradient={addColorStop(){}};
const ctx=new Proxy({}, {get(_,k){return k==='createRadialGradient'||k==='createLinearGradient'?()=>dummyGradient:(...args)=>{ops.push(k);for(const a of args)if(typeof a==='number')assert(Number.isFinite(a),String(k))}},set(){return true}});
for(const theme of ['orbe','sol','dial']){
 const html=vmc.tmStage({dur:600,run:true,theme},300);
 assert(html.includes('data-art="'+theme+'"'));assert(html.includes('50%'));assert(html.includes('tmDigits'));
 if(theme==='dial')assert(html.includes('role="slider"'));
 for(const f of [0,.5,1])for(const dims of [[320,340],[600,390]])vmc.tmArtDraw(ctx,...dims,theme,1.5,f);
}
assert(s.includes('>Turnos</button>'));assert(ops.includes('fill')&&ops.includes('stroke'));console.log('PASS: three original motion artworks, responsive geometry, progress extremes, accessible dial, Turnos filter');
