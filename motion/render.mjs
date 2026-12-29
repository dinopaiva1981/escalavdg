// npm install && npm run render -- access  (login, boot, access)
import {mkdtempSync,copyFileSync,writeFileSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join,resolve} from 'node:path';
import {execFileSync} from 'node:child_process';
const mode=process.argv[2]||'login';
const seconds=new Map([['login',8],['access',1],['boot',3]]).get(mode);
if(!seconds)throw Error('Use login, boot ou access');
const scene=mkdtempSync(join(tmpdir(),'escala-'));
try{
 copyFileSync('node_modules/gsap/dist/gsap.min.js',join(scene,'gsap.min.js'));
 copyFileSync('orbit.js',join(scene,'orbit.js'));
 writeFileSync(join(scene,'index.html'),`
<!DOCTYPE html><html><head><meta charset="utf-8"><style>*{margin:0}#orbit{width:900px;height:440px;position:relative;overflow:hidden;background:#0b0c10}</style>
<script src="gsap.min.js"></script><script src="orbit.js"></script></head><body>
<div id="orbit" data-composition-id="orbit" data-width="900" data-height="440" data-duration="${seconds}" data-start="0"><canvas id="frame" width="900" height="440"></canvas></div>
<script>
const frame=document.getElementById('frame'),clock={s:0};
const tl=gsap.timeline({paused:true});
const draw=()=>escalaOrbit(frame,clock.s,'${mode}');
tl.to(clock,{s:${seconds},duration:${seconds},ease:'none',onUpdate:draw});draw();
window.__timelines={orbit:tl};
</script></body></html>
`);
 for(const args of [['lint',scene],['render',scene,'--fps','30','--workers','2','-o',resolve(mode+'.mp4')]])
  execFileSync('hyperframes',args,{stdio:'inherit'});
}finally{rmSync(scene,{recursive:true,force:true})}
