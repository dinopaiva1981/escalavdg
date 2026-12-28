import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";
import webpush from "npm:web-push@3.6.7";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SERVICE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY") || Deno.env.get("SUPABASE_PUBLISHABLE_KEY") || "";
const db = createClient(SUPABASE_URL, SERVICE_KEY, { auth: { persistSession: false } });
const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-cron-token",
  "Access-Control-Allow-Methods": "POST, OPTIONS"
};
const json = (data: any, statusOrOptions: any = 200) => { const status = typeof statusOrOptions === "number" ? statusOrOptions : (statusOrOptions?.status || 200); return new Response(JSON.stringify(data), { status, headers: { ...corsHeaders, "Content-Type": "application/json" } }); };
const TZ = "America/Sao_Paulo";
const START_DATE = "2026-12-15";
const ANCHOR = Date.UTC(2026, 11, 28);

function b64u(bytes: Uint8Array) {
  let s = ""; for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/=/g, "").replace(/\+/g, "-").replace(/\//g, "_");
}
function localParts(date = new Date()) {
  const parts = new Intl.DateTimeFormat("en-CA", { timeZone: TZ, year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", hourCycle: "h23" }).formatToParts(date);
  const v = Object.fromEntries(parts.map(p => [p.type, p.value]));
  return { date: `${v.year}-${v.month}-${v.day}`, minute: Number(v.hour) * 60 + Number(v.minute) };
}
function parseDate(s: string) { const [y,m,d] = s.split("-").map(Number); return new Date(Date.UTC(y,m-1,d)); }
function isoDate(d: Date) { return d.toISOString().slice(0,10); }
function addDays(s: string, n: number) { const d=parseDate(s); d.setUTCDate(d.getUTCDate()+n); return isoDate(d); }
function easter(y: number) {
  const a=y%19,b=Math.floor(y/100),c=y%100,d=Math.floor(b/4),e=b%4,f=Math.floor((b+8)/25),g=Math.floor((b-f+1)/3),h=(19*a+b-d-g+15)%30,i=Math.floor(c/4),k=c%4,l=(32+2*e+2*i-h-k)%7,m=Math.floor((a+11*h+22*l)/451),month=Math.floor((h+l-7*m+114)/31),day=((h+l-7*m+114)%31)+1;
  return new Date(Date.UTC(y,month-1,day));
}
function isHoliday(date: string) {
  const d=parseDate(date),y=d.getUTCFullYear(),m=d.getUTCMonth()+1,day=d.getUTCDate();
  if ((m===1&&day===1)||(m===4&&day===21)||(m===5&&day===1)||(m===9&&day===7)||(m===10&&day===12)||(m===11&&(day===2||day===15||day===20))||(m===12&&day===25)||(m===1&&day===25)||(m===7&&day===9)) return true;
  const e=easter(y),fri=new Date(e);fri.setUTCDate(fri.getUTCDate()-2);
  const corpus=new Date(e);corpus.setUTCDate(corpus.getUTCDate()+60);
  return date===isoDate(fri)||date===isoDate(corpus);
}
function groupAt(p: any, date: string) { let g=p.tl?.[0]?.group||p.group||"A"; for(const x of (p.tl||[])) if((x.from||"")<=date) g=x.group; return g; }
function dutyDay(p: any, date: string) { let day=""; for(const x of (p.plantaoTl||[])) if((x.from||"")<=date) day=x.day; return day || (["A","B"].includes(groupAt(p,date))?"domingo":"sabado"); }
function workStatus(p: any, date: string, state: any) {
  const key=p.id+"|"+date, ov=state.ov||{};
  if (ov[key]) return ov[key];
  if ((p.vac||[]).some((v:any)=>v.s&&v.e&&date>=v.s&&date<=v.e)) return "FE";
  const d=parseDate(date),dow=d.getUTCDay(),g=groupAt(p,date);
  if(g==="E") return dow===0||dow===6||isHoliday(date)?"F":"T";
  const anchorWeek=parseDate("2026-12-28");
  const monday=new Date(d); monday.setUTCDate(monday.getUTCDate()-((monday.getUTCDay()+6)%7));
  const week=Math.round((monday.getTime()-ANCHOR)/604800000);
  const odd=((week%2)+2)%2;
  const legacy=date<"2027-01-01";
  const sun=odd?"B":"A",sat=legacy?(odd?"C":"D"):(odd?"D":"C");
  const target=dutyDay(p,date)==="sabado"?sat:sun;
  const slot=(x:string)=>x==="A"||x==="C"?0:x==="B"||x==="D"?1:-1;
  const assigned=slot(g)>=0&&slot(g)===slot(target);
  if(dow===0) return dutyDay(p,date)==="domingo"&&assigned?"P":"F";
  if(dow===6) return dutyDay(p,date)==="sabado"&&assigned?"P":"F";
  if(dow===1) return assigned?"F":"T";
  return "T";
}
function duration(a: string,b: string) { if(!a||!b)return 0; const m=(x:string)=>Number(x.slice(0,2))*60+Number(x.slice(3,5)); const n=m(b)-m(a); return n<0?n+1440:n; }
function shiftFor(p:any,date:string,status:string,state:any) {
  const override=(state.ov||{})[p.id+"|"+date+"|h"];
  if(override) { const m=String(override).match(/^(\d\d:\d\d)-(\d\d:\d\d)$/); if(m)return {s:m[1],e:m[2],custom:true}; }
  if(status==="P")return p.wS&&p.wE?{s:p.wS,e:p.wE,custom:false}:null;
  if(p.start&&p.end)return {s:p.start,e:p.end,custom:false};
  return null;
}
function expectedMinutes(p:any,date:string,status:string,state:any) {
  const sh=shiftFor(p,date,status,state); if(!sh)return 0;
  const span=duration(sh.s,sh.e),d=parseDate(date),weekend=d.getUTCDay()===0||d.getUTCDay()===6;
  const bs=weekend&&status==="P"?p.wbS:p.bS,be=weekend&&status==="P"?p.wbE:p.bE;
  const net=span<=375?Math.min(span,360):!sh.custom&&bs&&be?span-duration(bs,be):span-60;
  const key=p.id+"|"+date;
  return Math.max(0,net-Number(state.ov?.[key+"|bhc"]||0))+Number(state.ov?.[key+"|bhe"]||0);
}
async function insertOnce(row:any) {
  const {error}=await db.from("notifications").insert(row);
  if(error && error.code!=="23505") throw error;
}
function actualMinutes(list:any[]){
 const minutes=(t:string)=>Number(t.slice(0,2))*60+Number(t.slice(3,5));
 let total=0,last=0;
 for(const [start,end] of list.map(e=>[minutes(e.start_time),minutes(e.start_time)+duration(e.start_time,e.end_time)]).sort((a,b)=>a[0]-b[0])){
  total+=Math.max(0,end-Math.max(start,last));last=Math.max(last,end);
 }
 return total;
}
async function ensureReminder(state:any,profiles:any[],today:string,minute:number){
 const people=state.people||[],cfg=state.cfg?.r7||{},from=cfg.cookeFrom>START_DATE?cfg.cookeFrom:START_DATE;
 const grouped=new Map<string,any[]>();
 const closed=await db.from("period_closure_status").select("period_month").eq("is_closed",true);
 if(closed.error)throw closed.error;
 const months=new Set((closed.data||[]).map(r=>String(r.period_month).slice(0,7)));
 for(let offset=0;;offset+=500){
  const {data,error}=await db.from("time_entries").select("person_id,work_date,start_time,end_time").gte("work_date",from).lt("work_date",today).order("id").range(offset,offset+499);
  if(error)throw error;
  for(const e of data||[]){const k=e.person_id+"|"+e.work_date;const list=grouped.get(k)||[];list.push(e);grouped.set(k,list)}
  if((data||[]).length<500)break;
 }
 const existing=await db.from("notifications").select("id,recipient_user_id,person_id,dedupe_key,type,data").in("type",["hours_reminder","system"]).or("type.eq.hours_reminder,data->>kind.eq.hours_late").limit(1000);
 if(existing.error)throw existing.error;
 const active=new Set<string>(), additions:any[]=[];
 for(const profile of profiles){
  if(profile.role!=="collaborator"||!profile.person_id)continue;
  const p=people.find((v:any)=>v.id===profile.person_id&&v.active!==false);
  if(!p||p.requiresHours===false)continue;
  const pending:string[]=[],streak:string[]=[];
  for(let d=from;d<today;d=addDays(d,1)){
   if(months.has(d.slice(0,7)))continue;
   const st=workStatus(p,d,state);if(st!=="T"&&st!=="P")continue;
   const list=grouped.get(p.id+"|"+d)||[];
   if(list.length)streak.length=0;else streak.push(d);
   if(!list.length||expectedMinutes(p,d,st,state)-actualMinutes(list)>10)pending.push(d);
  }
  if(!pending.length)continue;
  const first=pending[0],user=profile.auth_user_id,late=streak.length>3;
  const key="cooke:"+p.id+":"+first+":"+(late?"late":"pending");
  active.add(user+"|"+key);
  const st=workStatus(p,today,state),sh=shiftFor(p,today,st,state);
  const start=sh?Number(sh.s.slice(0,2))*60+Number(sh.s.slice(3,5))+30:540;
  const cur=existing.data?.find(n=>n.recipient_user_id===user&&n.dedupe_key===key);
  const content={title:late?"Mais de 3 dias de trabalho sem apontar":"Apontamento pendente",body:pending.length+" dia(s) com registros pendentes. Confira e complete seus apontamentos.",data:{tab:"horas",dates:pending,kind:"cooke"}};
  if(cur){if(JSON.stringify(cur.data?.dates)!==JSON.stringify(pending)){const r=await db.from("notifications").update({...content,read_at:null}).eq("id",cur.id);if(r.error)throw r.error}}
  else if(late||((st==="T"||st==="P")&&minute>=start))additions.push({...content,recipient_user_id:user,person_id:p.id,type:"hours_reminder",priority:"important",dedupe_key:key});
  else for(const n of existing.data||[])if(n.recipient_user_id===user&&n.type==="hours_reminder"&&n.data?.dates?.some((d:string)=>pending.includes(d)))active.add(user+"|"+n.dedupe_key);
  if(cfg.lateAlert!==false&&streak.length>Number(cfg.lateDays||3)){
   for(const mgr of profiles.filter(v=>v.role==="admin_master"||v.role==="manager"&&v.can_manage_hours)){
    const k="late|"+p.id+"|"+streak[0];active.add(mgr.auth_user_id+"|"+k);
    if(!existing.data?.some(n=>n.recipient_user_id===mgr.auth_user_id&&n.dedupe_key===k))
     additions.push({recipient_user_id:mgr.auth_user_id,person_id:p.id,type:"system",title:p.name+" está sem apontar",body:"Sem registro desde "+streak[0].split("-").reverse().join("/")+". Confira em Apontamentos.",priority:"important",data:{tab:"horas",kind:"hours_late",person_id:p.id},dedupe_key:k});
   }
  }
 }
 for(const n of additions)await insertOnce(n);
 const obsolete=(existing.data||[]).filter(n=>!active.has(n.recipient_user_id+"|"+n.dedupe_key)).map(n=>n.id);
 for(let i=0;i<obsolete.length;i+=50){const r=await db.from("notifications").delete().in("id",obsolete.slice(i,i+50));if(r.error)throw r.error}
}
async function dispatchPush(cfg:any,state:any,profiles:any[],now:{date:string,minute:number}) {
  if(!cfg.push_vapid_private_key||!cfg.push_vapid_public_key)return {sent:0,reason:"push_not_initialized"};
  webpush.setVapidDetails("https://github.com/dinopaiva1981/escalavdg",cfg.push_vapid_public_key,cfg.push_vapid_private_key);
  const {data:rows,error}=await db.from("notifications").select("id,recipient_user_id,title,body,data,priority,push_status").eq("push_status","pending").in("priority",["critical","important"]).order("created_at").limit(100);
  if(error)throw error;
  let sent=0;
  for(const n of (rows||[])) {
    const profile=profiles.find((p:any)=>p.auth_user_id===n.recipient_user_id);
    if(!profile)continue;
    if(profile.role==="collaborator"&&profile.person_id) {
      const person=(state.people||[]).find((p:any)=>p.id===profile.person_id&&p.active!==false);
      if(!person)continue;
      const st=workStatus(person,now.date,state);
      if(st!=="T"&&st!=="P"&&n.priority!=="critical")continue;
      if(n.priority!=="critical") {
        const sh=shiftFor(person,now.date,st,state);
        if(!sh)continue;
        const start=Number(sh.s.slice(0,2))*60+Number(sh.s.slice(3,5));
        const end=Number(sh.e.slice(0,2))*60+Number(sh.e.slice(3,5));
        const weekend=st==="P",bs=weekend?person.wbS:person.bS,be=weekend?person.wbE:person.bE;
        const inBreak=bs&&be&&now.minute>=Number(bs.slice(0,2))*60+Number(bs.slice(3,5))&&now.minute<Number(be.slice(0,2))*60+Number(be.slice(3,5));
        if(now.minute<start||now.minute>end||inBreak)continue;
      }
    }
    const {data:subs,error:subErr}=await db.from("push_subscriptions").select("id,endpoint,p256dh,auth").eq("user_id",n.recipient_user_id);
    if(subErr)throw subErr;
    if(!subs?.length){await db.from("notifications").update({push_status:"no_subscription",push_error:"no_subscription"}).eq("id",n.id);continue;}
    let success=false,failures:string[]=[];
    for(const s of subs) {
      try {
        await webpush.sendNotification({endpoint:s.endpoint,keys:{p256dh:s.p256dh,auth:s.auth}},JSON.stringify({title:n.title,body:n.body,tag:n.id,url:"./?tab=notificacoes",data:n.data||{}}),{TTL:86400});
        success=true;
      } catch(e:any) {
        const status=Number(e?.statusCode||e?.status||0);
        failures.push(String(e?.message||e));
        if(status===404||status===410) await db.from("push_subscriptions").delete().eq("id",s.id);
      }
    }
    if(success){await db.from("notifications").update({push_sent_at:new Date().toISOString(),push_status:"delivered",push_error:null}).eq("id",n.id);sent++;}
    else await db.from("notifications").update({push_status:"failed",push_error:failures.join("; ").slice(0,1000)}).eq("id",n.id);
  }
  return {sent,processed:rows?.length||0};
}
Deno.serve(async (req) => {
  if(req.method==="OPTIONS")return new Response("ok",{headers:corsHeaders});
  if(req.method!=="POST")return new Response("Method not allowed",{status:405,headers:corsHeaders});
  const url=new URL(req.url),auth=req.headers.get("Authorization")||"";
  if(url.searchParams.get("action")==="setup") {
    const token=auth.replace(/^Bearer\s+/i,"");
    if(!token)return json({error:"Sessão necessária."},401);
    const {data:userData,error:userError}=await db.auth.getUser(token);
    if(userError||!userData.user)return json({error:"Sessão inválida."},401);
    const {data:profile}=await db.from("staff_profiles").select("role,is_active").eq("auth_user_id",userData.user.id).maybeSingle();
    if(profile?.role!=="admin_master"||profile.is_active!==true)return json({error:"Somente o Admin Master pode ativar as notificações da equipe."},403);
    const {data:existing}=await db.rpc("get_push_runtime_config");
    if(existing?.push_vapid_public_key)return json({ready:true,public_key:existing.push_vapid_public_key,already_configured:true});
    const keys=webpush.generateVAPIDKeys();
    const tokenBytes=crypto.getRandomValues(new Uint8Array(48));
    const cronToken=b64u(tokenBytes);
    const {data:setup,error:setupError}=await db.rpc("initialize_push_runtime",{
      p_private_key:keys.privateKey,p_public_key:keys.publicKey,p_cron_token:cronToken,
      p_project_url:SUPABASE_URL,p_publishable_key:ANON_KEY
    });
    if(setupError)throw setupError;
    return json({ready:true,public_key:keys.publicKey,already_configured:!!setup?.already_configured});
  }
  if(url.searchParams.get("action")==="history") {
    const token=auth.replace(/^Bearer\s+/i,"");
    if(!token)return json({error:"Sessão necessária."},401);
    const {data:userData,error:userError}=await db.auth.getUser(token);
    if(userError||!userData.user)return json({error:"Sessão inválida."},401);
    const {data:profile}=await db.from("staff_profiles").select("role,is_active,can_manage_schedule,can_manage_hours").eq("auth_user_id",userData.user.id).maybeSingle();
    if(!profile||profile.is_active!==true||!(profile.role==="admin_master"||profile.can_manage_schedule===true||profile.can_manage_hours===true))return json({error:"Você não tem permissão para consultar o histórico."},403);
    const {data:announcements,error:annError}=await db.from("notification_announcements").select("id,sender_name,title,body,priority,target,recipient_count,status,error,created_at").order("created_at",{ascending:false}).limit(100);
    if(annError)throw annError;
    const ids=new Set((announcements||[]).map((a:any)=>a.id));
    const {data:notifications,error:notError}=await db.from("notifications").select("data,person_id,push_status,read_at").eq("type","system").order("created_at",{ascending:false}).limit(5000);
    if(notError)throw notError;
    const peopleById=new Map<string,string>();
    const {data:scale}=await db.from("scale_state").select("state").eq("id","main").single();
    for(const p of (scale?.state?.people||[]))peopleById.set(p.id,p.name||"Colaborador");
    const stats=new Map<string,any>();
    for(const n of (notifications||[])) { const id=n.data?.announcement_id;if(!id||!ids.has(id))continue;const x=stats.get(id)||{recipient_count:0,read_count:0,push_delivered:0,no_subscription:0,push_failed:0,push_pending:0,recipients:[]};x.recipient_count++;if(n.read_at)x.read_count++;if(n.push_status==="delivered")x.push_delivered++;else if(n.push_status==="no_subscription")x.no_subscription++;else if(n.push_status==="failed")x.push_failed++;else if(n.push_status==="pending")x.push_pending++;x.recipients.push({name:peopleById.get(n.person_id)||"Colaborador",push_status:n.push_status,read:!!n.read_at});stats.set(id,x); }
    const labels:any={all:"Toda a equipe",A:"Grupo A",B:"Grupo B",C:"Grupo C",D:"Grupo D",E:"Apoio"};
    return json({ok:true,announcements:(announcements||[]).map((a:any)=>Object.assign({},a,{target_label:labels[a.target]||a.target},stats.get(a.id)||{recipient_count:a.recipient_count,read_count:0,push_delivered:0,no_subscription:0,push_failed:0,push_pending:0,recipients:[]}))});
  }
  if(url.searchParams.get("action")==="announce") {
    const token=auth.replace(/^Bearer\s+/i,"");
    if(!token)return json({error:"Sessão necessária."},{status:401});
    const {data:userData,error:userError}=await db.auth.getUser(token);
    if(userError||!userData.user)return json({error:"Sessão inválida."},{status:401});
    const {data:profile}=await db.from("staff_profiles").select("role,is_active,can_manage_schedule,can_manage_hours,display_name").eq("auth_user_id",userData.user.id).maybeSingle();
    if(!profile||profile.is_active!==true||!(profile.role==="admin_master"||profile.can_manage_schedule===true||profile.can_manage_hours===true))return json({error:"Você não tem permissão para enviar comunicados."},403);
    const input=await req.json().catch(()=>({}));
    const title=String(input.title||"").trim().slice(0,100),body=String(input.body||"").trim().slice(0,600),target=String(input.target||"all"),priority=String(input.priority||"important");
    if(title.length<3||body.length<5)return json({error:"Informe um título e uma mensagem."},{status:400});
    if(target!=="all"&&!["A","B","C","D","E"].includes(target))return json({error:"Grupo inválido."},400);
    if(!["important","critical"].includes(priority))return json({error:"Prioridade inválida."},400);
    const {data:scale}=await db.from("scale_state").select("state").eq("id","main").single();
    const state=scale?.state||{},people=Array.isArray(state.people)?state.people:[];
    const {data:recipients,error:recError}=await db.from("staff_profiles").select("auth_user_id,person_id,role").eq("is_active",true);
    if(recError)throw recError;
    // Comunicados também chegam a quem os enviou (gestor/Admin Master).
    // Para os demais destinatários, preserva o filtro por grupo e inclui apenas colaboradores.
    const batch=(recipients||[]).filter((r:any)=>{
      if(r.auth_user_id===userData.user.id)return true;
      if(r.role!=="collaborator")return false;
      if(target==="all")return true;
      const person=people.find((p:any)=>p.id===r.person_id);
      return person&&groupAt(person,localParts().date)===target;
    });
    const announcementId=crypto.randomUUID();
    const {error:historyError}=await db.from("notification_announcements").insert({id:announcementId,sender_user_id:userData.user.id,sender_name:profile.display_name||"Gestão",title,body,priority,target,recipient_count:batch.length,status:"pending"});
    if(historyError)throw historyError;
    const rows=batch.map((r:any)=>({recipient_user_id:r.auth_user_id,person_id:r.person_id,type:"system",title,body,priority,data:{tab:"notificacoes",kind:"announcement",announcement_id:announcementId,sender:profile.display_name||"Gestão"},dedupe_key:"announcement:"+announcementId+":"+r.auth_user_id}));
    if(rows.length){const {error}=await db.from("notifications").insert(rows);if(error){await db.from("notification_announcements").update({status:"failed",error:String(error.message||error).slice(0,1000)}).eq("id",announcementId);throw error;}}
    const {error:sentError}=await db.from("notification_announcements").update({status:"sent"}).eq("id",announcementId);
    if(sentError)throw sentError;
    let pushAttempt:any={sent:0,processed:0};
    if(priority==="critical"){
      const {data:pushCfg,error:pushCfgError}=await db.rpc("get_push_runtime_config");
      if(!pushCfgError&&pushCfg?.push_vapid_private_key&&pushCfg?.push_vapid_public_key){
        const {data:allProfiles,error:allProfilesError}=await db.from("staff_profiles").select("auth_user_id,person_id,role,is_active,can_manage_hours").eq("is_active",true);
        if(allProfilesError)throw allProfilesError;
        pushAttempt=await dispatchPush(pushCfg,state,allProfiles||[],localParts());
      }else pushAttempt={sent:0,processed:0,reason:"push_not_initialized"};
    }
    return json({ok:true,announcement_id:announcementId,recipients:rows.length,priority,push:pushAttempt});
  }
  const {data:cfg,error:cfgError}=await db.rpc("get_push_runtime_config");
  if(cfgError||!cfg?.push_cron_token)return json({error:"Push ainda não inicializado."},503);
  if(req.headers.get("x-cron-token")!==cfg.push_cron_token)return json({error:"Forbidden"},403);
  const now=localParts();
  const {data:scale,error:scaleError}=await db.from("scale_state").select("state").eq("id","main").single();
  if(scaleError)throw scaleError;
  const {data:profiles,error:profileError}=await db.from("staff_profiles").select("auth_user_id,person_id,role,is_active,can_manage_hours").eq("is_active",true);
  if(profileError)throw profileError;
  try{await ensureReminder(scale.state||{},profiles||[],now.date,now.minute)}catch(e){console.error("Cooke",String(e))}
  const push=await dispatchPush(cfg,scale.state||{},profiles||[],now);
  return json({ok:true,local_date:now.date,local_minute:now.minute,...push});
});

