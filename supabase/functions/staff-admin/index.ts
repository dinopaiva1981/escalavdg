import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const PROJECT_REF = "gybdcnxirnjrzdmrpncl";
const parseMap = (value: string | undefined) => { try { return JSON.parse(value || "{}"); } catch { return {}; } };
const anonKey = Deno.env.get("SUPABASE_ANON_KEY") || parseMap(Deno.env.get("SUPABASE_PUBLISHABLE_KEYS")).default;
const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || parseMap(Deno.env.get("SUPABASE_SECRET_KEYS")).default;
if (!SUPABASE_URL || !anonKey || !serviceKey) throw new Error("Supabase admin environment is incomplete.");

const admin = createClient(SUPABASE_URL, serviceKey, { auth: { persistSession: false, autoRefreshToken: false } });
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
const validCode = (value: string) => /^[a-zA-Z0-9_-]{5,32}$/.test(value);
// Código curto e fácil de ditar: 6 caracteres, sem I/O/0/1 para evitar confusão.
const codeFromName = (name: string) => {
  const base = name.normalize("NFD").replace(/[\u0300-\u036f]/g, "")
    .toUpperCase().replace(/[^A-Z0-9]+/g, "-").replace(/^-+|-+$/g, "").slice(0, 32);
  return base.length >= 5 ? base : (base + "-01").slice(0, 32);
};
const makePassword = () => {
  const raw = crypto.getRandomValues(new Uint8Array(32));
  return btoa(String.fromCharCode(...raw)).replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");
};
const internalEmail = (hash: string) => `u-${hash.slice(0, 40)}@login.${PROJECT_REF}.supabase.co`;
const profileFields = "auth_user_id,display_name,person_id,role,can_manage_schedule,can_manage_hours,must_change_password,is_active,created_at,updated_at";

async function authenticatedMaster(req: Request) {
  const authorization = req.headers.get("Authorization") || "";
  if (!authorization.startsWith("Bearer ")) return null;
  const userClient = createClient(SUPABASE_URL, anonKey, { auth: { persistSession: false, autoRefreshToken: false } });
  const verified = await userClient.auth.getUser(authorization.slice(7).trim());
  if (verified.error || !verified.data.user) return null;
  const profile = await admin.from("staff_profiles").select("role,is_active,must_change_password")
    .eq("auth_user_id", verified.data.user.id).maybeSingle();
  if (profile.error || profile.data?.role !== "admin_master" || profile.data?.is_active !== true || profile.data?.must_change_password !== false) return null;
  return verified.data.user;
}

async function createAccount(body: Record<string, unknown>) {
  const displayName = String(body.display_name || "").trim().slice(0, 100);
  const roleChoice = body.role === "manager" ? "manager" : "collaborator";
  const canSchedule = roleChoice === "manager" && body.can_manage_schedule === true;
  const canHours = roleChoice === "manager" && body.can_manage_hours === true;
  const personId = body.person_id == null || body.person_id === "" ? null : String(body.person_id).slice(0, 80);
  const code = String(body.login_code || "").trim();
  const codeHash = await sha256(normalizeCode(code));
  const email = internalEmail(codeHash);
  const tempPassword = makePassword();

  if (displayName.length < 2) return reply({ error: "Informe o nome do usuário." }, 400);
  if (!validCode(code)) return reply({ error: "Defina um código de 5 a 32 caracteres, usando letras, números, hífen ou sublinhado." }, 400);
  if (roleChoice === "manager" && !canSchedule && !canHours) return reply({ error: "Um gestor precisa receber pelo menos uma das duas permissões." }, 400);
  if (roleChoice === "collaborator" && !personId) return reply({ error: "Vincule o colaborador a uma pessoa cadastrada." }, 400);

  const created = await admin.auth.admin.createUser({
    email, password: tempPassword, email_confirm: true,
    user_metadata: { display_name: displayName },
  });
  if (created.error || !created.data.user) return reply({ error: "Não foi possível criar a conta. Confira se o código já está em uso." }, 409);
  const userId = created.data.user.id;

  try {
    const profile = await admin.from("staff_profiles").insert({
      auth_user_id: userId, display_name: displayName, person_id: personId,
      role: roleChoice, can_manage_schedule: canSchedule, can_manage_hours: canHours,
      must_change_password: true, is_active: true,
    });
    if (profile.error) throw profile.error;
    const alias = await admin.from("staff_login_aliases").insert({
      code_hash: codeHash, auth_user_id: userId, synthetic_email: email,
    });
    if (alias.error) throw alias.error;
    return reply({
      ok: true,
      credentials: { login_code: code, temporary_password: tempPassword },
      profile: { auth_user_id: userId, display_name: displayName, person_id: personId, role: roleChoice,
        can_manage_schedule: canSchedule, can_manage_hours: canHours, must_change_password: true, is_active: true },
    });
  } catch (_error) {
    await admin.auth.admin.deleteUser(userId);
    return reply({ error: "Falha ao salvar o perfil. A conta não foi mantida." }, 500);
  }
}

async function route(req: Request, body: Record<string, unknown>) {
  const user = await authenticatedMaster(req);
  if (!user) return reply({ error: "Acesso restrito ao Admin Master." }, 403);
  const action = String(body.action || "");
  if (action === "list") {
    const result = await admin.from("staff_profiles").select(profileFields).order("display_name");
    if (result.error) return reply({ error: "Não foi possível carregar os usuários." }, 500);
    return reply({ accounts: result.data || [] });
  }
  if (action === "create") return await createAccount(body);

  const targetId = String(body.auth_user_id || "");
  if (!targetId) return reply({ error: "Usuário não informado." }, 400);
  const target = await admin.from("staff_profiles").select("auth_user_id,role,person_id")
    .eq("auth_user_id", targetId).maybeSingle();
  if (target.error || !target.data) return reply({ error: "Usuário não encontrado." }, 404);
  if (target.data.role === "admin_master") return reply({ error: "A conta Admin Master não pode ser alterada por este painel." }, 403);

  if (action === "change_code") {
    const code = String(body.login_code || "").trim();
    if (!validCode(code)) return reply({ error: "O código deve ter de 5 a 32 caracteres, usando letras, números, hífen ou sublinhado." }, 400);
    const codeHash = await sha256(normalizeCode(code));
    const email = internalEmail(codeHash);
    const collision = await admin.from("staff_login_aliases").select("auth_user_id").eq("code_hash", codeHash).maybeSingle();
    if (collision.error) return reply({ error: "Não foi possível validar o código." }, 500);
    if (collision.data && collision.data.auth_user_id !== targetId) return reply({ error: "Esse código já está em uso por outra conta. Escolha outro." }, 409);
    const alias = await admin.from("staff_login_aliases").select("code_hash,synthetic_email").eq("auth_user_id", targetId).maybeSingle();
    if (alias.error || !alias.data) return reply({ error: "Código atual não encontrado para esta conta." }, 404);
    if (alias.data.code_hash === codeHash) return reply({ ok: true, login_code: code });
    const authUpdate = await admin.auth.admin.updateUserById(targetId, { email, email_confirm: true });
    if (authUpdate.error) return reply({ error: "Não foi possível atualizar o identificador de acesso." }, 409);
    const aliasUpdate = await admin.from("staff_login_aliases").update({ code_hash: codeHash, synthetic_email: email })
      .eq("auth_user_id", targetId);
    if (aliasUpdate.error) {
      await admin.auth.admin.updateUserById(targetId, { email: alias.data.synthetic_email, email_confirm: true });
      return reply({ error: "Não foi possível salvar o novo código. O código anterior foi mantido." }, 500);
    }
    return reply({ ok: true, login_code: code });
  }
  if (action === "permissions") {
    const canSchedule = body.can_manage_schedule === true;
    const canHours = body.can_manage_hours === true;
    const personId = body.person_id == null || body.person_id === "" ? null : String(body.person_id).slice(0, 80);
    const role = canSchedule || canHours ? "manager" : "collaborator";
    if (role === "collaborator" && !personId) return reply({ error: "Um colaborador precisa estar vinculado a uma pessoa." }, 400);
    const update = await admin.from("staff_profiles").update({
      display_name: String(body.display_name || "").trim().slice(0, 100) || undefined,
      person_id: personId, role, can_manage_schedule: canSchedule, can_manage_hours: canHours,
      updated_at: new Date().toISOString(),
    }).eq("auth_user_id", targetId);
    if (update.error) return reply({ error: "Não foi possível salvar as permissões. Verifique se a pessoa já está vinculada a outra conta." }, 409);
    return reply({ ok: true });
  }
  if (action === "active") {
    const active = body.is_active === true;
    const update = await admin.from("staff_profiles").update({ is_active: active, updated_at: new Date().toISOString() })
      .eq("auth_user_id", targetId);
    if (update.error) return reply({ error: "Não foi possível alterar o status da conta." }, 500);
    return reply({ ok: true, is_active: active });
  }
  if (action === "reset_password") {
    const temporaryPassword = makePassword();
    const reset = await admin.auth.admin.updateUserById(targetId, { password: temporaryPassword });
    if (reset.error) return reply({ error: "Não foi possível redefinir a senha." }, 500);
    const update = await admin.from("staff_profiles").update({ must_change_password: true, updated_at: new Date().toISOString() })
      .eq("auth_user_id", targetId);
    if (update.error) return reply({ error: "A senha foi redefinida, mas não foi possível atualizar a confirmação de primeiro acesso." }, 500);
    return reply({ ok: true, temporary_password: temporaryPassword });
  }
  return reply({ error: "Ação inválida." }, 400);
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return reply({ error: "Método não permitido." }, 405);
  try { return await route(req, await req.json()); }
  catch (_error) { return reply({ error: "Não foi possível processar a solicitação." }, 500); }
});
