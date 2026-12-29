// Shared deterministic renderer for the HyperFrames timeline and the live page.
function escalaOrbit(canvas,seconds,mode='login',light=false){
 const ctx=canvas.getContext('2d'), tau=Math.PI*2, sin=Math.sin,cos=Math.cos;
 const loop=mode==='login',exit=mode==='access',t=seconds*tau/(loop?8:exit?1.6:3);
 const ease=x=>1-(1-Math.max(0,Math.min(x,1)))**3;
 const rise=exit?ease(seconds/.42):1, burst=exit?ease((seconds-.68)/.42):0;
 // Keep transparent bleed around the artwork. Expand the composited layer
 // during the handoff, so the orbit never hits the drawing surface.
 const padded=canvas.width===1080&&canvas.height===660;
 ctx.resetTransform();ctx.clearRect(0,0,canvas.width,canvas.height);
 ctx.translate(canvas.width/2,canvas.height/2);
 if(!padded)ctx.scale(canvas.width/900,canvas.height/440);
 if(exit&&padded)canvas.style.transform='rotate('+burst*.4+'rad) scale('+(1+burst*1.9)+')';
 const lime=light?'#519000':'#ccff51',vio=light?'#7652ed':'#ae8aff',aqua=light?'#05817f':'#65f8cd';
 function glow(x,y,r,c,a){
  let g=ctx.createRadialGradient(x,y,0,x,y,r);g.addColorStop(0,c);g.addColorStop(1,c+'00');ctx.globalAlpha=a;ctx.fillStyle=g;ctx.fillRect(x-r,y-r,2*r,2*r)
 }
 function star(x,y,r,c,a,rot){
  ctx.save();ctx.translate(x,y);ctx.rotate(rot);ctx.scale(r,r);ctx.globalAlpha=a;ctx.fillStyle=c;
  ctx.fill(new Path2D('M0 -1Q.1 -.1 1 0Q.1 .1 0 1Q-.1 .1 -1 0Q-.1 -.1 0 -1'));ctx.restore()
 }
 const zoom=.36+.64*rise+(padded?0:burst*1.9);
 ctx.scale(zoom,zoom);
 ctx.rotate(-.13+.06*sin(t)+(exit?(.8*(1-rise)+(padded?0:burst*.4)):0));
 glow(-159,25,200,lime,.12);glow(163,-26,200,vio,.2);
 for(let i=1;i<75;i++){
  const a=i*2.4+.065*tau*sin(t+i),r=1+sin(i*13)*.21;
  const x=cos(a)*332*r,y=sin(a)*159*r;
  const f=(1+sin(i*5+t*2))*.5;
  star(x,y,(i%9===0?8:2.8)*(.45+f),i%2?lime:vio,.18+.63*f,t*.5)
 }
 const ribbon=ctx.createLinearGradient(-290,90,290,-90);
 for(const [n,c] of [[0,lime],[.3,aqua],[.59,vio],[.85,light?'#7946ed':'#e2c5ff'],[1,vio]])ribbon.addColorStop(n,c);
 function point(a,h){
  const w=sin(3*a-2*t),z=cos(3*a-2*t);
  return [cos(a)*(295+20*sin(a+t)+h*36*w)+18*sin(2*a+t),sin(a)*(124+27*cos(2*a+t)+h*42*z)+18*cos(3*a-t)]
 }
 ctx.strokeStyle=ribbon;
 for(let j=-13;j<=13;j++){
  ctx.beginPath();const h=j/13;
  for(let k=0;k<=144;k++){let [x,y]=point(k*tau/144,h);ctx.lineTo(x,y)}
  ctx.closePath();ctx.globalAlpha=j===0?.76:.14+.19*Math.abs(h);ctx.lineWidth=j===0?2:1.08;ctx.stroke()
 }
 for(let i=0;i<7;i++){
  const a=t+i*tau/7,c=i<5?lime:vio;
  const [x,y]=point(a,0),r=6+3.7*(1+sin(a));
  glow(x,y,4*r,c,.52);
  const g=ctx.createRadialGradient(x-r*.4,y-r*.45,0,x,y,r);
  g.addColorStop(0,'#fff');g.addColorStop(.52,c);g.addColorStop(1,i<5?'#77b631':'#6940de');
  ctx.fillStyle=g;ctx.globalAlpha=1;ctx.beginPath();ctx.arc(x,y,r,0,tau);ctx.fill()
 }
 ctx.rotate(.13-.06*sin(t));ctx.scale(2.1,2.1);ctx.translate(-50,-47);
 const ink=ctx.createLinearGradient(22,24,58,80);ink.addColorStop(0,light?'#302c42':'#edffab');ink.addColorStop(.55,light?'#0b0c11':'#caff4d');ink.addColorStop(1,light?'#111526':'#6ed66e');
 ctx.strokeStyle=ink;ctx.lineCap='round';ctx.lineJoin='round';ctx.lineWidth=10.2;
 ctx.setLineDash([155*rise,180]);
 ctx.stroke(new Path2D('M37 27.5H15.5v17.6c2.6-2 5.8-3 9.2-3 7.9 0 13.6 5.6 13.6 12.8S32.6 67.8 24.7 67.8c-4.9 0-9.2-2.3-11.1-5.8M62 36.6c1.4-5.4 6.3-9.1 11.9-9.1 6.8 0 11.7 4.9 11.7 10.8 0 4.4-2.3 7.5-6.5 11.2L62.5 66.8h23'));
 ctx.setLineDash([]);glow(50,46,16,vio,.28);
 star(50,46,9+sin(t*3)*1.6+burst*20,vio,1,Math.PI/4+t/4);
 ctx.globalAlpha=1;
}
