import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const PROJECT_REF = "gybdcnxirnjrzdmrpncl";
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
const normalizeCode = (value: unknown) => String(value || "").trim().toLowerCase();
const isValidCode = (value: string) => /^[a-zA-Z0-9_-]{5,32}$/.test(value);
const internalEmail = (hash: string) => `u-${hash.slice(0, 40)}@login.${PROJECT_REF}.supabase.co`;
const profileFields = "auth_user_id,display_name,person_id,role,can_manage_schedule,can_manage_hours,must_change_password,is_active";

async function signInForCode(code: string, password: string) {
  if (!isValidCode(code) || password.length < 1 || password.length > 200) {
    return reply({ error: "Código ou senha inválidos." }, 401);
  }
  const resolved = await admin.rpc("resolve_staff_login", { p_login_code: code });
  const email = typeof resolved.data === "string" ? resolved.data : null;
  if (resolved.error || !email) return reply({ error: "Código ou senha inválidos." }, 401);

  const signed = await authClient().auth.signInWithPassword({ email, password });
  if (signed.error || !signed.data.session || !signed.data.user) {
    return reply({ error: "Código ou senha inválidos." }, 401);
  }

  const profile = await admin.from("staff_profiles").select(profileFields)
    .eq("auth_user_id", signed.data.user.id).eq("is_active", true).maybeSingle();
  if (profile.error || !profile.data) {
    return reply({ error: "Conta indisponível. Procure o administrador." }, 403);
  }

  return reply({
    access_token: signed.data.session.access_token,
    refresh_token: signed.data.session.refresh_token,
    expires_in: signed.data.session.expires_in,
    token_type: signed.data.session.token_type,
    profile: profile.data,
  });
}

async function bootstrap(body: Record<string, unknown>) {
  const token = String(body.bootstrap_token || "").trim();
  const code = String(body.login_code || "").trim();
  const password = String(body.password || "");
  const displayName = String(body.display_name || "").trim().slice(0, 100);
  if (token.length < 48 || !isValidCode(code) || password.length < 12 || password.length > 200 || displayName.length < 2) {
    return reply({ error: "Confira o código de configuração, o código de acesso, o nome e use uma senha com pelo menos 12 caracteres." }, 400);
  }

  const tokenHash = await sha256(token);
  const claimed = await admin.rpc("claim_admin_bootstrap", { p_token_hash: tokenHash });
  if (claimed.error || claimed.data !== true) {
    return reply({ error: "Configuração inicial inválida, expirada ou já utilizada." }, 403);
  }

  const codeHash = await sha256(normalizeCode(code));
  const email = internalEmail(codeHash);
  let authUserId: string | null = null;
  try {
    const created = await admin.auth.admin.createUser({
      email, password, email_confirm: true,
      user_metadata: { display_name: displayName },
    });
    if (created.error || !created.data.user) throw created.error || new Error("Auth user was not created.");
    authUserId = created.data.user.id;

    const profile = await admin.from("staff_profiles").insert({
      auth_user_id: authUserId, display_name: displayName, person_id: null,
      role: "admin_master", can_manage_schedule: true, can_manage_hours: true,
      must_change_password: false, is_active: true,
    });
    if (profile.error) throw profile.error;

    const alias = await admin.from("staff_login_aliases").insert({
      code_hash: codeHash, auth_user_id: authUserId, synthetic_email: email,
    });
    if (alias.error) throw alias.error;

    return await signInForCode(code, password);
  } catch (_error) {
    if (authUserId) await admin.auth.admin.deleteUser(authUserId);
    await admin.rpc("release_admin_bootstrap", { p_token_hash: tokenHash });
    return reply({ error: "Não foi possível concluir a configuração inicial. Tente novamente com o mesmo código de configuração." }, 500);
  }
}

async function acknowledgePasswordChange(req: Request) {
  const authorization = req.headers.get("Authorization") || "";
  if (!authorization.startsWith("Bearer ")) return reply({ error: "Sessão inválida." }, 401);
  const token = authorization.slice(7).trim();
  const userClient = createClient(SUPABASE_URL, anonKey, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data, error } = await userClient.auth.getUser(token);
  if (error || !data.user) return reply({ error: "Sessão inválida." }, 401);
  const updated = await admin.from("staff_profiles")
    .update({ must_change_password: false, updated_at: new Date().toISOString() })
    .eq("auth_user_id", data.user.id).eq("is_active", true);
  if (updated.error) return reply({ error: "Não foi possível atualizar o perfil." }, 500);
  return reply({ ok: true });
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return reply({ error: "Método não permitido." }, 405);
  try {
    const body = await req.json();
    const action = String(body.action || "");
    if (action === "login") return await signInForCode(String(body.login_code || "").trim(), String(body.password || ""));
    if (action === "bootstrap") return await bootstrap(body);
    if (action === "ack_password_change") return await acknowledgePasswordChange(req);
    return reply({ error: "Ação inválida." }, 400);
  } catch (_error) {
    return reply({ error: "Não foi possível processar a solicitação." }, 500);
  }
});
