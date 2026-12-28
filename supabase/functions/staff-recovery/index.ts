import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const parseMap = (value: string | undefined) => { try { return JSON.parse(value || "{}"); } catch { return {}; } };
const anonKey = Deno.env.get("SUPABASE_ANON_KEY") || parseMap(Deno.env.get("SUPABASE_PUBLISHABLE_KEYS")).default;
const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || parseMap(Deno.env.get("SUPABASE_SECRET_KEYS")).default;
if (!SUPABASE_URL || !anonKey || !serviceKey) throw new Error("Supabase Auth environment is incomplete.");

const admin = createClient(SUPABASE_URL, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
const authClient = () => createClient(SUPABASE_URL, anonKey, { auth: { persistSession: false, autoRefreshToken: false } });
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Vary": "Origin",
};
const reply = (body: unknown, status = 200) => new Response(JSON.stringify(body), {
  status, headers: { ...cors, "Content-Type": "application/json", "Cache-Control": "no-store" },
});
const sha256 = async (value: string) => {
  const hash = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return Array.from(new Uint8Array(hash), (b) => b.toString(16).padStart(2, "0")).join("");
};
Deno.serve(async(req)=>{
 if(req.method==='OPTIONS')return new Response('ok',{headers:cors});
 const fail=()=>reply({error:'Não foi possível validar os dados.'},400);
 if(req.method!=='POST')return fail();
 try{
  const b=await req.json();
  if(b.action==='issue'){
   const {data,error}=await authClient().auth.getUser((req.headers.get('authorization')||'').replace(/^Bearer /i,''));
   if(error||!data.user?.email||!b.password)return fail();
   const id=data.user.id;
   const {data:profile}=await admin.from('staff_profiles').select('is_active,must_change_password').eq('auth_user_id',id).single();
   if(!profile?.is_active||profile.must_change_password)return fail();
   const verifier=authClient();
   const check=await verifier.auth.signInWithPassword({email:data.user.email,password:String(b.password)});
   if(check.error||check.data.user?.id!==id)return fail();
   await verifier.auth.signOut({scope:'local'});
   const key=Array.from(crypto.getRandomValues(new Uint8Array(24)),v=>v.toString(16).padStart(2,'0')).join('');
   const result=await admin.from('staff_recovery_keys').upsert({user_id:id,digest:await sha256(key),issued:new Date().toISOString()});
   return result.error?fail():reply({key});
  }
  const key=String(b.key||'').trim().toLowerCase(),password=String(b.password||'');
  if(b.action!=='recover'||!/^[a-f0-9]{48}$/.test(key)||password.length<10||password.length>128)return fail();
  const digest=await sha256(key);
  const {data:found}=await admin.from('staff_recovery_keys').select('user_id').eq('digest',digest).maybeSingle();
  if(!found)return fail();
  const {data:alias}=await admin.rpc('resolve_staff_login',{p_login_code:String(b.code||'').trim()});
  const {data:u}=await admin.auth.admin.getUserById(found.user_id);
  const {data:profile}=await admin.from('staff_profiles').select('is_active,must_change_password').eq('auth_user_id',found.user_id).single();
  if(!alias||u.user?.email!==alias||!profile?.is_active||profile.must_change_password)return fail();
  const {data:used}=await admin.from('staff_recovery_keys').delete().eq('digest',digest).eq('user_id',found.user_id).select('user_id').maybeSingle();
  if(!used)return fail();
  const updated=await admin.auth.admin.updateUserById(used.user_id,{password});
  if(updated.error)return reply({consumed:true});
  return reply({ok:true});
 }catch{return fail()}
});
