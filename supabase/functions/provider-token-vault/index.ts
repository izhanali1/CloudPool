const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

const encode = (bytes: Uint8Array) => btoa(String.fromCharCode(...bytes))
  .replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (request.method !== "POST") return Response.json({ error: "Method not allowed" }, { status: 405, headers: corsHeaders });

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  const masterKey = Deno.env.get("TOKEN_ENCRYPTION_KEY");
  const bearer = request.headers.get("Authorization");
  if (!supabaseUrl || !anonKey || !serviceRoleKey || !masterKey || !bearer?.startsWith("Bearer ")) {
    return Response.json({ error: "Token vault is not configured" }, { status: 503, headers: corsHeaders });
  }

  try {
    const userResponse = await fetch(`${supabaseUrl}/auth/v1/user`, {
      headers: { apikey: anonKey, Authorization: bearer },
    });
    if (!userResponse.ok) return Response.json({ error: "Authentication required" }, { status: 401, headers: corsHeaders });
    const user = await userResponse.json();
    const body = await request.json();
    if (typeof body.provider !== "string" || typeof body.account_id !== "string" || typeof body.access_token !== "string") {
      if (body.operation === "delete" && typeof body.provider === "string" && typeof body.account_id === "string") {
        const query = new URLSearchParams({ user_id: `eq.${user.id}`, provider: `eq.${body.provider}`, account_id: `eq.${body.account_id}` });
        const deleted = await fetch(`${supabaseUrl}/rest/v1/cloudpool_provider_tokens?${query}`, {
          method: "DELETE",
          headers: { apikey: serviceRoleKey, Authorization: `Bearer ${serviceRoleKey}` },
        });
        if (!deleted.ok) return Response.json({ error: "Unable to delete encrypted token" }, { status: 500, headers: corsHeaders });
        return Response.json({ deleted: true }, { headers: corsHeaders });
      }
      return Response.json({ error: "Invalid provider token payload" }, { status: 400, headers: corsHeaders });
    }
    const keyText = masterKey.replaceAll("-", "+").replaceAll("_", "/");
    const paddedKey = keyText.padEnd(Math.ceil(keyText.length / 4) * 4, "=");
    const rawKey = Uint8Array.from(atob(paddedKey), (char) => char.charCodeAt(0));
    if (rawKey.length !== 32) return Response.json({ error: "TOKEN_ENCRYPTION_KEY must decode to 32 bytes" }, { status: 503, headers: corsHeaders });
    const key = await crypto.subtle.importKey("raw", rawKey, "AES-GCM", false, ["encrypt"]);
    const nonce = crypto.getRandomValues(new Uint8Array(12));
    const cleartext = new TextEncoder().encode(JSON.stringify({
      access_token: body.access_token,
      refresh_token: body.refresh_token ?? null,
      expires_at: body.expires_at ?? null,
    }));
    const ciphertext = await crypto.subtle.encrypt({ name: "AES-GCM", iv: nonce }, key, cleartext);
    const stored = await fetch(`${supabaseUrl}/rest/v1/cloudpool_provider_tokens?on_conflict=user_id,provider,account_id`, {
      method: "POST",
      headers: {
        apikey: serviceRoleKey,
        Authorization: `Bearer ${serviceRoleKey}`,
        "Content-Type": "application/json",
        Prefer: "resolution=merge-duplicates,return=minimal",
      },
      body: JSON.stringify({
        user_id: user.id,
        provider: body.provider,
        account_id: body.account_id,
        encrypted_payload: encode(new Uint8Array(ciphertext)),
        nonce: encode(nonce),
        updated_at: new Date().toISOString(),
      }),
    });
    if (!stored.ok) return Response.json({ error: "Unable to store encrypted token" }, { status: 500, headers: corsHeaders });
    return Response.json({ stored: true }, { headers: corsHeaders });
  } catch (_error) {
    return Response.json({ error: "Token vault request failed" }, { status: 500, headers: corsHeaders });
  }
});
