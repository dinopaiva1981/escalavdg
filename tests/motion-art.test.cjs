const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path');
const s=fs.readFileSync(path.join(__dirname,'../index.html'),'utf8');
const c=vm.createContext({Math,GX:{},gxClamp:(v,a,b)=>Math.max(a,Math.min(b,v)),gxPal:()=>'<svg/>',tmFmt:()=> '05:00',tmEndLabel:()=> '15:00'});
vm.runInContext(s.slice(s.indexOf('const TMI='),s.indexOf('function gxTimerW')),c);
for(const theme of ['orbe','sol','dial']){const markup=c.gxStage({dur:600,run:true,theme,label:'Café'},300);assert(markup.includes('data-gx="'+theme+'"'));assert(markup.includes('tmDigits'));if(theme==='dial')assert(markup.includes('role="slider"'));for(const f of [0,.5,1]){c.tmSync({dur:600,run:true},600*f);assert.equal(c.GX.tm.f,f)}}
assert(s.includes('function gxFrame')&&s.includes('requestAnimationFrame(gxFrame)'));
console.log('PASS: three canvas scenes, timer progress extremes, accessible dial and animation loop');
