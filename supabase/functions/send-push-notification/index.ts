import { createClient } from "npm:@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "content-type, x-homagram-webhook-secret",
};

let cachedAccessToken: { value: string; expiresAt: number } | null = null;

function base64Url(bytes: Uint8Array): string {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

function pemToBytes(pem: string): Uint8Array {
  const body = pem.replace(/-----BEGIN PRIVATE KEY-----/g, "")
    .replace(/-----END PRIVATE KEY-----/g, "")
    .replace(/\s/g, "");
  const binary = atob(body);
  return Uint8Array.from(binary, (char) => char.charCodeAt(0));
}

async function getGoogleAccessToken(serviceAccount: {
  client_email: string;
  private_key: string;
  token_uri?: string;
}): Promise<string> {
  if (cachedAccessToken && cachedAccessToken.expiresAt > Date.now() + 60_000) {
    return cachedAccessToken.value;
  }

  const now = Math.floor(Date.now() / 1000);
  const header = base64Url(new TextEncoder().encode(JSON.stringify({ alg: "RS256", typ: "JWT" })));
  const claims = base64Url(new TextEncoder().encode(JSON.stringify({
    iss: serviceAccount.client_email,
    sub: serviceAccount.client_email,
    aud: serviceAccount.token_uri ?? "https://oauth2.googleapis.com/token",
    scope: "https://www.googleapis.com/auth/firebase.messaging",
    iat: now,
    exp: now + 3600,
  })));
  const unsigned = `${header}.${claims}`;
  const key = await crypto.subtle.importKey(
    "pkcs8",
    pemToBytes(serviceAccount.private_key),
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = new Uint8Array(await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5", key, new TextEncoder().encode(unsigned),
  ));
  const assertion = `${unsigned}.${base64Url(signature)}`;
  const tokenResponse = await fetch(serviceAccount.token_uri ?? "https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion,
    }),
  });
  const tokenBody = await tokenResponse.json();
  if (!tokenResponse.ok || !tokenBody.access_token) {
    throw new Error(`Google OAuth token exchange failed (${tokenResponse.status})`);
  }
  cachedAccessToken = {
    value: tokenBody.access_token,
    expiresAt: Date.now() + Number(tokenBody.expires_in ?? 3600) * 1000,
  };
  return cachedAccessToken.value;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") {
    return Response.json({ error: "Method not allowed" }, { status: 405, headers: corsHeaders });
  }

  const expectedSecret = Deno.env.get("HOMAGRAM_PUSH_WEBHOOK_SECRET");
  const suppliedSecret = req.headers.get("x-homagram-webhook-secret");
  if (!expectedSecret || suppliedSecret !== expectedSecret) {
    // Safe diagnostics only: never log or return either secret.
    console.warn("Webhook authentication diagnostic", {
      expectedSecretPresent: Boolean(expectedSecret),
      suppliedSecretPresent: suppliedSecret !== null,
      expectedLength: expectedSecret?.length ?? 0,
      suppliedLength: suppliedSecret?.length ?? 0,
      exactMatch: Boolean(expectedSecret && suppliedSecret === expectedSecret),
    });
    return Response.json({ error: "Unauthorized" }, { status: 401, headers: corsHeaders });
  }

  try {
    const payload = await req.json();
    const row = payload?.record;
    if (payload?.type !== "INSERT" || payload?.table !== "notifications" ||
        payload?.schema !== "public" || !row?.id || !row?.recipient_id) {
      return Response.json({ ignored: true }, { status: 200, headers: corsHeaders });
    }

    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    const firebaseJson = Deno.env.get("FIREBASE_SERVICE_ACCOUNT_JSON");
    if (!supabaseUrl || !serviceRoleKey || !firebaseJson) {
      throw new Error("Required server configuration is missing");
    }

    const admin = createClient(supabaseUrl, serviceRoleKey, {
      auth: { autoRefreshToken: false, persistSession: false },
    });

    const { data: preference } = await admin
      .from("user_notification_preferences")
      .select("social_enabled,messages_enabled")
      .eq("user_id", row.recipient_id)
      .maybeSingle();

    const isMessage = ["message_new", "support_message", "support_reply"].includes(String(row.type ?? ""));
    // Official service announcements are mandatory and bypass personal social/message preferences.
    if (row.type !== "official_announcement" && preference &&
        (isMessage ? preference.messages_enabled === false : preference.social_enabled === false)) {
      return Response.json({ skipped: "notifications_disabled" }, { status: 200, headers: corsHeaders });
    }

    const { data: installations, error: installationsError } = await admin
      .from("user_push_tokens")
      .select("token")
      .eq("user_id", row.recipient_id);
    if (installationsError) throw installationsError;
    if (!installations?.length) {
      console.warn("Push skipped: recipient has no registered installation IDs.", {
        notificationType: String(row.type ?? ""),
      });
      return Response.json({ sent: 0, reason: "no_registered_devices" }, { status: 200, headers: corsHeaders });
    }

    const serviceAccount = JSON.parse(firebaseJson);
    if (!serviceAccount.project_id || !serviceAccount.client_email || !serviceAccount.private_key) {
      throw new Error("Firebase service account JSON is incomplete");
    }
    const accessToken = await getGoogleAccessToken(serviceAccount);
    let title = "HomaGram";
    let body = String(row.message ?? "اعلان جدیدی دارید").slice(0, 240);
    let imageUrl: string | null = null;
    let actionUrl: string | null = null;
    let priority = "normal";
    if (row.type === "official_announcement") {
      const { data: announcement } = await admin.from("official_announcements")
        .select("title,body,image_url,action_url,priority")
        .eq("id", row.entity_id).maybeSingle();
      if (announcement) {
        title = String(announcement.title ?? "اطلاعیه رسمی HomaGram").slice(0, 120);
        body = String(announcement.body ?? body).slice(0, 240);
        imageUrl = announcement.image_url ?? null;
        actionUrl = announcement.action_url ?? null;
        priority = String(announcement.priority ?? "normal");
      }
    }
    if (row.type === "message_new" && row.entity_type === "conversation" && row.entity_id) {
      const { data: conversation } = await admin.from("conversations")
        .select("id,kind,title,photo_path")
        .eq("id", row.entity_id)
        .eq("kind", "channel")
        .maybeSingle();
      if (conversation) {
        const { data: channel } = await admin.from("channels")
          .select("conversation_id")
          .eq("conversation_id", row.entity_id)
          .maybeSingle();
        if (channel) {
          const channelName = String(conversation.title ?? "کانال").trim() || "کانال";
          title = channelName;
          body = `${channelName} پیام جدیدی فرستاد.`;
          const photoPath = conversation.photo_path;
          if (photoPath) {
            const { data: signedPhoto } = await admin.storage
              .from("conversation-photos")
              .createSignedUrl(String(photoPath), 1800);
            imageUrl = signedPhoto?.signedUrl ?? null;
          }
        }
      }
    }
    let sent = 0;
    const failures: string[] = [];

    for (const installation of installations) {
      const token = String(installation.token ?? "");
      if (!token) continue;
      const response = await fetch(
        `https://fcm.googleapis.com/v1/projects/${encodeURIComponent(serviceAccount.project_id)}/messages:send`,
        {
          method: "POST",
          headers: {
            "Authorization": `Bearer ${accessToken}`,
            "Content-Type": "application/json",
          },
          body: JSON.stringify({
            message: {
              fid: token,
              notification: {
                title,
                body,
                ...(imageUrl ? { image: imageUrl } : {}),
              },
              data: {
                notification_id: String(row.id),
                type: String(row.type ?? ""),
                entity_id: String(row.entity_id ?? ""),
                entity_type: String(row.entity_type ?? ""),
                image_url: imageUrl ?? "",
                action_url: actionUrl ?? "",
                priority,
              },
              android: {
                priority: "high",
                notification: {
                  icon: "ic_stat_homagram",
                  color: "#3195F5",
                  channel_id: "homagram_general",
                  ...(imageUrl ? { image: imageUrl } : {}),
                },
              },
            },
          }),
        },
      );
      if (response.ok) {
        sent++;
      } else {
        const errorText = await response.text();
        failures.push(`${response.status}:${errorText.slice(0, 180)}`);
        if (response.status === 404 || errorText.includes("UNREGISTERED")) {
          await admin.from("user_push_tokens").delete().eq("token", token);
        }
      }
    }

    if (failures.length > 0) {
      console.error("FCM delivery completed with failures.", {
        notificationType: String(row.type ?? ""),
        attempted: installations.length,
        sent,
        failed: failures.length,
        failures,
      });
    } else {
      console.info("FCM delivery completed.", {
        notificationType: String(row.type ?? ""),
        attempted: installations.length,
        sent,
      });
    }
    return Response.json({ sent, failed: failures.length, failures }, {
      status: 200,
      headers: corsHeaders,
    });
  } catch (error) {
    console.error("Push delivery failed:", error);
    return Response.json({ error: "Push delivery failed" }, {
      status: 500,
      headers: corsHeaders,
    });
  }
});
