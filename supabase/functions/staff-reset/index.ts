// Escala 5×2 · staff-reset — "Esqueci minha senha" com aprovação do Admin Master
// A pessoa pede com o código de acesso e vê um número de 2 dígitos.
// O Admin Master escolhe esse número entre três; a tela da pessoa libera a nova senha.
// Usa só as variáveis que o Supabase já fornece (SUPABASE_URL e SUPABASE_SERVICE_ROLE_KEY).
// Publicar com "Verify JWT" DESLIGADO: quem esqueceu a senha ainda não tem sessão.
import { createClient } from "npm:@supabase/supabase-js@2";

const MINUTES = 30;
const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { persistSession: false, autoRefreshToken: false },
});
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json", "Cache-Control": "no-store" } });
const hex = (b: Uint8Array) => [...b].map((x) => x.toString(16).padStart(2, "0")).join("");
const sha = async (s: string) => hex(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s))));
const norm = (s: unknown) => String(s ?? "").trim().toLowerCase();
const rnd = (n: number) => { // sorteio uniforme de 0 a n-1
  const lim = Math.floor(0x100000000 / n) * n, a = new Uint32Array(1);
  do crypto.getRandomValues(a); while (a[0] >= lim);
  return a[0] % n;
};
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

type Profile = Record<string, unknown> & { auth_user_id: string; display_name: string; role: string; is_active: boolean };

// Mesma resolução de código do login. Não usar metadados editáveis.
async function findAccount(code: string): Promise<string | null> {
  const { data: alias, error } = await db.rpc("resolve_staff_login", {p_login_code: code});
  if (error) throw error;
  if (!alias) return null;
  const result = await db.from("staff_login_aliases").select("auth_user_id").eq("synthetic_email",alias).maybeSingle();
  if(result.error) throw result.error;
  return result.data?.auth_user_id ?? null;
}

async function admin(req: Request): Promise<Profile | null> {
  const token = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "");
  if (!token) return null;
  const { data } = await db.auth.getUser(token);
  if (!data?.user) return null;
  const { data: p } = await db.from("staff_profiles").select("auth_user_id,display_name,role,is_active,must_change_password").eq("auth_user_id", data.user.id).maybeSingle();
  return p && p.role === "admin_master" && p.is_active && !p.must_change_password ? (p as Profile) : null;
}

async function notifyAdmins(name: string | null, code: string) {
  const { data: adm } = await db.from("staff_profiles").select("auth_user_id").eq("role", "admin_master").eq("is_active", true);
  const base = (adm ?? []).filter((a) => a.auth_user_id).map((a) => ({
    recipient_user_id: a.auth_user_id,
    title: "Pedido de nova senha",
    body: `${name ?? "Código " + code} esqueceu a senha. Abra a plataforma e confirme o número que aparece na tela da pessoa.`,
    data: { kind: "password_reset", tab: "admin" },
  }));
  if (!base.length) return;
  const { error } = await db.from("notifications").insert(base.map((n) => ({ ...n, type: "system", priority: "important" })));
  if (error) throw error;
}

/** Pedido da pessoa, conferido pelo segredo que só a tela dela conhece. */
async function mine(b: Record<string, unknown>) {
  if (!UUID.test(String(b.id)) || typeof b.secret !== "string") return null;
  const { data } = await db.from("password_requests").select("*").eq("id", b.id).eq("secret_hash", await sha(b.secret)).maybeSingle();
  return data;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "Método não permitido." }, 405);
  try {
    const b = await req.json().catch(() => ({})) as Record<string, unknown>;
    const now = new Date(), nowIso = now.toISOString();

    if (b.action === "request") {
      const code = norm(b.login_code);
      if (!/^[a-z0-9._-]{3,32}$/.test(code)) return json({ error: "Confira o código de acesso." }, 400);
      const ip = await sha((req.headers.get("x-forwarded-for") ?? "").split(",")[0].trim() + Deno.env.get("SUPABASE_URL"));
      const since = new Date(now.getTime() - 36e5).toISOString();
      const count = async (col: string, v: string) =>
        (await db.from("password_requests").select("id", { count: "exact", head: true }).eq(col, v).gte("created_at", since)).count ?? 0;
      const total = (await db.from("password_requests").select("id", { count: "exact", head: true }).gte("created_at", since)).count ?? 0;
      if (await count("login_code", code) >= 4 || await count("ip_hash", ip) >= 12 || total >= 60) {
        return json({ error: "Muitos pedidos seguidos. Aguarde uma hora ou fale com o Admin Master." }, 429);
      }
      const uid = await findAccount(code);
      const nums = new Set<string>();
      while (nums.size < 3) nums.add(String(10 + rnd(90)));
      const options = [...nums], number = options[rnd(3)], secret = hex(crypto.getRandomValues(new Uint8Array(32)));
      const { data, error } = await db.from("password_requests").insert({
        login_code: code, auth_user_id: uid, secret_hash: await sha(secret), number, options, ip_hash: ip,
        expires_at: new Date(now.getTime() + MINUTES * 6e4).toISOString(),
      }).select("id").single();
      if (error) throw error;
      let name: string | null = null;
      if (uid) name = (await db.from("staff_profiles").select("display_name").eq("auth_user_id", uid).maybeSingle()).data?.display_name ?? null;
      if (uid) await notifyAdmins(name, code).catch((e) => console.error("aviso:", e));
      // resposta igual para código existente ou não
      return json({ id: data.id, secret, number, minutes: MINUTES });
    }

    if (b.action === "status" || b.action === "cancel" || b.action === "finish") {
      const r = await mine(b);
      if (!r) return b.action==="finish" ? json({error:"Pedido expirado."},409) : json({ status: "expired" });
      const status = Date.parse(r.expires_at) < now.getTime() && r.status !== "done" ? "expired" : r.status;
      if (b.action === "status") return json({ status });
      if (b.action === "cancel") {
        await db.from("password_requests").update({ status: "cancelled" }).eq("id", r.id).in("status", ["pending", "approved"]);
        return json({ ok: true });
      }
      const password = String(b.password ?? "");
      if (status !== "approved" || !r.auth_user_id) return json({ error: "Este pedido não está mais liberado. Faça um novo." }, 409);
      if (password.length < 8 || password.length > 128) return json({ error: "Use de 8 a 128 caracteres." }, 400);
      // só uma tentativa por vez consegue consumir a aprovação
      const { data: got } = await db.from("password_requests").update({ status: "done", used_at: nowIso })
        .eq("id", r.id).eq("status", "approved").gt("expires_at", nowIso).select("id");
      if (!got?.length) return json({ error: "Este pedido já foi usado. Faça um novo." }, 409);
      const { data: p } = await db.from("staff_profiles").select("is_active").eq("auth_user_id", r.auth_user_id).maybeSingle();
      if (!p?.is_active || !r.decided_by || r.decided_by===r.auth_user_id || await findAccount(r.login_code)!==r.auth_user_id) return json({ error: "Esta conta está bloqueada. Fale com o Admin Master." }, 403);
      const { error } = await db.auth.admin.updateUserById(r.auth_user_id, { password });
      if (error) {
        await db.from("password_requests").update({ status: "cancelled" }).eq("id", r.id);
        return json({ error: "A senha não foi aceita. Faça um novo pedido e escolha outra senha." }, 400);
      }
      const { error: pe } = await db.from("staff_profiles").update({ must_change_password: false }).eq("auth_user_id", r.auth_user_id);
      if (pe) console.error("perfil:", pe.message);
      return json({ ok: true });
    }

    if (b.action === "list" || b.action === "approve" || b.action === "deny") {
      const me = await admin(req);
      if (!me) return json({ error: "Só o Admin Master pode ver e aprovar pedidos." }, 403);
      if (b.action === "list") {
        const { data, error } = await db.from("password_requests").select("id,login_code,auth_user_id,options,created_at,expires_at")
          .not("auth_user_id","is",null).neq("auth_user_id",me.auth_user_id).eq("status", "pending").gt("expires_at", nowIso).order("created_at", { ascending: false }).limit(20);
        if (error) throw error;
        const ids = [...new Set((data ?? []).map((r) => r.auth_user_id).filter(Boolean))];
        const { data: ps } = ids.length ? await db.from("staff_profiles").select("auth_user_id,display_name").in("auth_user_id", ids) : { data: [] };
        // o número certo nunca vai para a tela do Admin Master
        return json({ requests: (data ?? []).map((r) => ({ id: r.id, code: r.login_code, created_at: r.created_at, expires_at: r.expires_at, options: r.options,
          account: (ps ?? []).find((p) => p.auth_user_id === r.auth_user_id) ?? null })) });
      }
      if (!UUID.test(String(b.id))) return json({ error: "Pedido inválido." }, 400);
      const decided = { decided_at: nowIso, decided_by: me.auth_user_id };
      if (b.action === "deny") {
        await db.from("password_requests").update({ status: "denied", ...decided }).eq("id", b.id).eq("status", "pending");
        return json({ ok: true });
      }
      const { data: r } = await db.from("password_requests").select("*").eq("id", b.id).eq("status", "pending").gt("expires_at", nowIso).maybeSingle();
      if (!r) return json({ error: "Este pedido expirou ou já foi respondido." }, 409);
      if (String(b.number) !== r.number) { // uma chance só: número errado encerra o pedido
        await db.from("password_requests").update({ status: "denied", ...decided }).eq("id", r.id).eq("status", "pending");
        return json({ ok: false });
      }
      const uid = r.auth_user_id;
      if (!uid || me.auth_user_id===uid || await findAccount(r.login_code)!==uid) return json({error:"Pedido indisponível."},409);
      if (!UUID.test(uid)) return json({ error: "Escolha a conta da pessoa." }, 400);
      const { data: p } = await db.from("staff_profiles").select("is_active").eq("auth_user_id", uid).maybeSingle();
      if (!p?.is_active) return json({ error: "Esta conta está bloqueada ou não existe." }, 409);
      await db.from("password_requests").update({status:"cancelled"}).eq("auth_user_id",uid).eq("status","approved").lte("expires_at",nowIso);
      const { data: up } = await db.from("password_requests").update({ status: "approved", auth_user_id: uid, ...decided }).eq("id", r.id).eq("status", "pending").select("id");
      return up?.length ? json({ ok: true }) : json({ error: "Este pedido já foi respondido." }, 409);
    }
    return json({ error: "Ação desconhecida." }, 400);
  } catch (e) {
    console.error("staff-reset: falha interna");
    return json({ error: "Não foi possível concluir agora. Tente de novo em instantes." }, 500);
  }
});
