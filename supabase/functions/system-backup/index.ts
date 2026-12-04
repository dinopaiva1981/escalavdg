import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
const url=Deno.env.get("SUPABASE_URL")!, serviceKey=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const db=createClient(url,serviceKey,{auth:{persistSession:false,autoRefreshToken:false}});
const bucket="system-backups";
const cors={"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, apikey, content-type, x-backup-cron-secret","Access-Control-Allow-Methods":"POST, OPTIONS"};
const json=(v:unknown,s=200)=>new Response(JSON.stringify(v),{status:s,headers:{...cors,"Content-Type":"application/json"}});
async function adminActor(req:Request){
 const auth=req.headers.get("Authorization")||"";if(!auth.startsWith("Bearer "))throw new Error("Sessão obrigatória");
 const {data:{user},error}=await db.auth.getUser(auth.slice(7));if(error||!user)throw new Error("Sessão inválida");
 const {data:p}=await db.from("staff_profiles").select("role,display_name,is_active,must_change_password").eq("auth_user_id",user.id).maybeSingle();
 if(!p||p.role!=="admin_master"||!p.is_active||p.must_change_password)throw new Error("Acesso exclusivo do Admin Master");
 return{id:user.id,name:p.display_name||"Admin Master"};
}
async function backup(category:"daily"|"monthly"|"yearly",actor:{id:string|null,name:string}){
 const tables=["scale_state","projects","time_entries","period_closures","period_closure_status","period_closure_events","staff_profiles","system_backup_audit"] as const;
 const data:Record<string,unknown[]>={};
 for(const table of tables){const {data:rows,error}=await db.from(table).select("*");if(error)throw new Error("Falha ao ler "+table+": "+error.message);data[table]=rows||[];}
 const payload={format:"greencave-system-backup",version:1,category,created_at:new Date().toISOString(),created_by:actor,includes:tables,excludes:["auth.users","staff_login_aliases","admin_bootstrap","passwords","access_tokens","refresh_tokens","service_role_key"],data};
 const bytes=new TextEncoder().encode(JSON.stringify(payload));if(bytes.byteLength>50*1024*1024)throw new Error("Backup excede o limite de 50 MB");
 const digest=await crypto.subtle.digest("SHA-256",bytes),checksum=Array.from(new Uint8Array(digest),b=>b.toString(16).padStart(2,"0")).join("");
 const path=category+"/"+new Date().toISOString().replaceAll(":","-")+"-"+crypto.randomUUID()+".json";
 const {error:up}=await db.storage.from(bucket).upload(path,new Blob([bytes],{type:"application/json"}),{contentType:"application/json",upsert:false});if(up)throw new Error("Falha ao armazenar backup: "+up.message);
 const {data:m,error:me}=await db.from("system_backups").insert({category,storage_path:path,file_size_bytes:bytes.byteLength,checksum_sha256:checksum,created_by:actor.id,metadata:{tables,version:1}}).select("*").single();
 if(me){await db.storage.from(bucket).remove([path]);throw new Error("Falha ao registrar backup: "+me.message);}
 await db.from("system_backup_audit").insert({action:"created",backup_id:m.id,actor_user_id:actor.id,actor_name:actor.name,details:{category,bytes:bytes.byteLength,checksum}});
 const keep=category==="daily"?30:category==="monthly"?12:5;
 const {data:old}=await db.from("system_backups").select("id,storage_path").eq("category",category).order("created_at",{ascending:false}).range(keep,9999);
 if(old?.length){await db.storage.from(bucket).remove(old.map(x=>x.storage_path));await db.from("system_backups").delete().in("id",old.map(x=>x.id));await db.from("system_backup_audit").insert({action:"deleted",actor_user_id:actor.id,actor_name:actor.name,details:{retention:keep,removed:old.length,category}});}
 return{id:m.id,category,created_at:m.created_at,file_size_bytes:bytes.byteLength,checksum_sha256:checksum};
}
Deno.serve(async(req:Request)=>{
 if(req.method==="OPTIONS")return new Response("ok",{headers:cors});if(req.method!=="POST")return json({error:"Método não permitido"},405);
 try{
  const body=await req.json().catch(()=>({})),secret=req.headers.get("x-backup-cron-secret");let actor={id:null as string|null,name:"Agendamento automático"},cron=false;
  if(secret){const {data,error}=await db.rpc("backup_cron_authorized",{p_secret:secret});if(error||data!==true)return json({error:"Agendamento não autorizado"},401);cron=true;}else actor=await adminActor(req);
  const action=String(body.action||"create");
  if(action==="create"){const cat=String(body.category||"daily") as "daily"|"monthly"|"yearly";if(!["daily","monthly","yearly"].includes(cat))return json({error:"Categoria inválida"},400);return json({backup:await backup(cat,actor)});}
  if(cron)return json({error:"Ação não permitida"},403);
  if(action==="list"){const {data,error}=await db.from("system_backups").select("id,category,file_size_bytes,checksum_sha256,created_at,metadata").order("created_at",{ascending:false}).limit(100);if(error)throw error;return json({backups:data||[]});}
  if(action==="download"||action==="restore"){
   const id=String(body.backupId||"");if(!/^[0-9a-f-]{36}$/i.test(id))return json({error:"Identificador inválido"},400);
   const {data:item,error}=await db.from("system_backups").select("*").eq("id",id).single();if(error||!item)return json({error:"Backup não encontrado"},404);
   const {data:file,error:fe}=await db.storage.from(bucket).download(item.storage_path);if(fe||!file)throw new Error("Arquivo de backup indisponível");
   const bytes=new Uint8Array(await file.arrayBuffer()),digest=await crypto.subtle.digest("SHA-256",bytes),sum=Array.from(new Uint8Array(digest),b=>b.toString(16).padStart(2,"0")).join("");if(sum!==item.checksum_sha256)throw new Error("Integridade do backup inválida (SHA-256)");
   if(action==="download"){await db.from("system_backup_audit").insert({action:"downloaded",backup_id:id,actor_user_id:actor.id,actor_name:actor.name});return new Response(bytes,{headers:{...cors,"Content-Type":"application/json",'Content-Disposition':'attachment; filename="backup-sistema-'+item.category+'-'+id+'.json"',"X-Backup-SHA256":sum}});}
   const payload=JSON.parse(new TextDecoder().decode(bytes)),expected=["scale_state","projects","time_entries","period_closures","period_closure_status","period_closure_events","staff_profiles","system_backup_audit"];
   if(payload.format!=="greencave-system-backup"||payload.version!==1||!payload.data||expected.some(k=>!Array.isArray(payload.data[k])))return json({error:"Estrutura do arquivo inválida"},400);
   const {data:restored,error:re}=await db.rpc("restore_system_backup",{p_payload:payload,p_actor:actor.id});if(re)throw new Error("Restauração transacional falhou: "+re.message);return json({restored,backupId:id,checksum:sum});
  }
  return json({error:"Ação desconhecida"},400);
 }catch(e){const m=e instanceof Error?e.message:"Erro interno";return json({error:m},m.includes("Admin Master")||m.includes("Sessão")?403:500);}
});