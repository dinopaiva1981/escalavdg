const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const s=fs.readFileSync(path.join(__dirname,'../index.html'),'utf8');
const wx=s.slice(s.indexOf('function gxWxW'),s.indexOf('function gxWxSum'));
assert(wx.includes('preserveAspectRatio="none"'));
assert(!/<text\b/.test(wx),'Do not stretch typography inside weather SVG');
assert(wx.includes('class="wx-v"')&&wx.includes('id="wxIn"'));
for(const t of ['Som do alarme','data-tm-go','data-tm-reset','data-tm-theme','>Turnos</button>','prefers-reduced-motion'])assert(s.includes(t),t);
console.log('PASS: weather HTML labels, hourly control, timer controls, shift label and reduced-motion support');
