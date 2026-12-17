/*
 * SOURCE RECOVERY NOTE
 * Recovered on 2026-12-17 from the active Supabase deployment.
 * Deployed function version: 7
 * Supabase function id: 204a491e-3603-436b-bae8-4bc3a4fc3725
 * Deployment bundle SHA-256 (ezbr_sha256): eaa374025448e7ecd47ebc1f8bb76185fe56fbf2982cb4678b865ea472747b5c
 * This is recovered deployed source, not proof of the original authoring history.
 * Review and test before modifying or redeploying.
 */

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (req.method !== "POST") {
    return Response.json(
      { success: false, message: "Method not allowed" },
      { status: 405, headers: corsHeaders },
    );
  }

  const appName = Deno.env.get("AZAMPAY_APP_NAME");
  const clientId = Deno.env.get("AZAMPAY_CLIENT_ID");
  const clientSecret = Deno.env.get("AZAMPAY_CLIENT_SECRET");

  const checks = {
    app_name: Boolean(appName),
    client_id: Boolean(clientId),
    client_secret: Boolean(clientSecret),
  };

  if (!appName || !clientId || !clientSecret) {
    return Response.json(
      {
        success: false,
        code: "MISSING_AZAMPAY_SECRETS",
        checks,
      },
      { status: 500, headers: corsHeaders },
    );
  }

  try {
    const response = await fetch(
      "https://authenticator-sandbox.azampay.co.tz/AppRegistration/GenerateToken",
      {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "Accept": "application/json",
        },
        body: JSON.stringify({
          appName,
          clientId,
          clientSecret,
        }),
      },
    );

    const result = await response.json();

    const accessToken =
      result?.data?.accessToken ?? result?.accessToken;

    if (!response.ok || !accessToken) {
      return Response.json(
        {
          success: false,
          code: "AZAMPAY_AUTH_FAILED",
          provider_status: response.status,
          message: result?.message || "AzamPay authentication failed.",
        },
        { status: 502, headers: corsHeaders },
      );
    }

    return Response.json(
      {
        success: true,
        message: "AzamPay Sandbox authentication successful.",
        token_received: true,
      },
      { status: 200, headers: corsHeaders },
    );
  } catch {
    return Response.json(
      {
        success: false,
        code: "AZAMPAY_CONNECTION_ERROR",
        message: "Could not connect to AzamPay Sandbox.",
      },
      { status: 502, headers: corsHeaders },
    );
  }
});
