import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";

const CORS_HEADERS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const VALID_ROLES = new Set(["admin", "staff", "accountant", "viewer"]);

function jsonResponse(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS_HEADERS, "Content-Type": "application/json" },
  });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: CORS_HEADERS });
  }
  if (req.method !== "POST") {
    return jsonResponse({ error: "Method not allowed" }, 405);
  }

  try {
    const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
    if (!supabaseUrl || !serviceRoleKey) {
      return jsonResponse({ error: "Server configuration missing" }, 500);
    }

    const authHeader = req.headers.get("Authorization") || "";
    const token = authHeader.replace(/^Bearer\s+/i, "").trim();
    if (!token) {
      return jsonResponse({ error: "Missing authorization token" }, 401);
    }

    const adminClient = createClient(supabaseUrl, serviceRoleKey, {
      auth: { autoRefreshToken: false, persistSession: false },
    });

    const { data: userData, error: authErr } = await adminClient.auth.getUser(token);
    const caller = userData?.user;
    if (authErr || !caller) {
      return jsonResponse({ error: "Invalid or expired session" }, 401);
    }

    const { data: callerProfile, error: profErr } = await adminClient
      .from("user_profiles")
      .select("id, role, is_active")
      .eq("id", caller.id)
      .maybeSingle();

    if (profErr || !callerProfile || !callerProfile.is_active || callerProfile.role !== "admin") {
      return jsonResponse({ error: "Forbidden: Admin privileges required" }, 403);
    }

    const body = await req.json().catch(() => ({}));
    const action = String(body?.action || "");

    if (action === "list") {
      const { data, error } = await adminClient
        .from("user_profiles")
        .select("id, email, full_name, role, is_active, created_at, updated_at")
        .order("created_at", { ascending: true });
      if (error) return jsonResponse({ error: error.message }, 400);
      return jsonResponse({ users: data || [] });
    }

    if (action === "create") {
      const email = String(body?.email || "").trim().toLowerCase();
      const fullName = String(body?.full_name || "").trim();
      const password = String(body?.password || "");
      const role = String(body?.role || "staff").trim().toLowerCase();

      if (!/^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(email)) {
        return jsonResponse({ error: "Enter a valid email address" }, 400);
      }
      if (!fullName) {
        return jsonResponse({ error: "Full name is required" }, 400);
      }
      if (password.length < 8) {
        return jsonResponse({ error: "Password must be at least 8 characters" }, 400);
      }
      if (!VALID_ROLES.has(role)) {
        return jsonResponse({ error: "Invalid RBAC role" }, 400);
      }

      const { data: created, error: createErr } = await adminClient.auth.admin.createUser({
        email,
        password,
        email_confirm: true,
        app_metadata: { role, provisioned_by: caller.id },
        user_metadata: { full_name: fullName },
      });
      if (createErr || !created?.user) {
        return jsonResponse({ error: createErr?.message || "Failed to create Auth user" }, 400);
      }

      const { data: profile, error: insErr } = await adminClient
        .from("user_profiles")
        .insert({
          id: created.user.id,
          email,
          full_name: fullName,
          role,
          is_active: true,
          created_by: caller.id,
        })
        .select("id, email, full_name, role, is_active, created_at, updated_at")
        .single();

      if (insErr) {
        await adminClient.auth.admin.deleteUser(created.user.id);
        return jsonResponse({ error: insErr.message }, 400);
      }

      return jsonResponse({ user: profile }, 201);
    }

    if (action === "update") {
      const targetId = String(body?.user_id || "").trim();
      const fullName = String(body?.full_name || "").trim();
      const role = String(body?.role || "").trim().toLowerCase();
      const isActive = Boolean(body?.is_active);

      if (!targetId) return jsonResponse({ error: "user_id is required" }, 400);
      if (!fullName) return jsonResponse({ error: "Full name is required" }, 400);
      if (!VALID_ROLES.has(role)) return jsonResponse({ error: "Invalid RBAC role" }, 400);
      if (targetId === caller.id && (role !== "admin" || !isActive)) {
        return jsonResponse({ error: "You cannot demote or deactivate your own Admin account" }, 400);
      }

      const { data: updated, error: updErr } = await adminClient
        .from("user_profiles")
        .update({ full_name: fullName, role, is_active: isActive })
        .eq("id", targetId)
        .select("id, email, full_name, role, is_active, created_at, updated_at")
        .single();

      if (updErr) return jsonResponse({ error: updErr.message }, 400);

      const { error: authUpdErr } = await adminClient.auth.admin.updateUserById(targetId, {
        app_metadata: { role },
        user_metadata: { full_name: fullName },
        ban_duration: isActive ? "none" : "876000h",
      });
      if (authUpdErr) return jsonResponse({ error: authUpdErr.message }, 400);

      return jsonResponse({ user: updated });
    }

    if (action === "reset_password") {
      const targetId = String(body?.user_id || "").trim();
      const password = String(body?.password || "");
      if (!targetId) return jsonResponse({ error: "user_id is required" }, 400);
      if (password.length < 8) return jsonResponse({ error: "Password must be at least 8 characters" }, 400);

      const { error: pwErr } = await adminClient.auth.admin.updateUserById(targetId, { password });
      if (pwErr) return jsonResponse({ error: pwErr.message }, 400);

      return jsonResponse({ ok: true });
    }

    if (action === "delete") {
      const targetId = String(body?.user_id || "").trim();
      if (!targetId) return jsonResponse({ error: "user_id is required" }, 400);
      if (targetId === caller.id) {
        return jsonResponse({ error: "You cannot delete your own Admin account" }, 400);
      }

      const { error: delErr } = await adminClient.auth.admin.deleteUser(targetId);
      if (delErr) return jsonResponse({ error: delErr.message }, 400);

      return jsonResponse({ ok: true });
    }

    return jsonResponse({ error: `Unknown action: ${action}` }, 400);
  } catch (err) {
    return jsonResponse({ error: err instanceof Error ? err.message : "Unexpected error" }, 500);
  }
});
