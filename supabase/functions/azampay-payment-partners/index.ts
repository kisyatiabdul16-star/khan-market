/*
 * SOURCE RECOVERY NOTE
 * Recovered on 2026-12-17 from the active Supabase deployment.
 * Deployed function version: 1
 * Supabase function id: 48f11f86-94bb-4386-84b1-589908e8400c
 * Deployment bundle SHA-256 (ezbr_sha256): 2e39c4e84bd553985b76104f9bdd90cb240ec575c7e7641734401df9780c3f20
 * This is recovered deployed source, not proof of the original authoring history.
 * Review and test before modifying or redeploying.
 */

const corsHeaders = {
  "Access-Control-Allow-Origin": "https://kisyatiabdul16-star.github.io",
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
      { success: false, code: "METHOD_NOT_ALLOWED" },
      { status: 405, headers: corsHeaders },
    );
  }

  const appName = Deno.env.get("AZAMPAY_APP_NAME");
  const clientId = Deno.env.get("AZAMPAY_CLIENT_ID");
  const clientSecret = Deno.env.get("AZAMPAY_CLIENT_SECRET");

  if (!appName || !clientId || !clientSecret) {
    return Response.json(
      {
        success: false,
        code: "MISSING_AZAMPAY_SECRETS",
      },
      { status: 500, headers: corsHeaders },
    );
  }

  try {
    // Step 1: Authenticate with AzamPay
    const authResponse = await fetch(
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

    const authResult = await authResponse.json();

    const accessToken =
      authResult?.data?.accessToken ?? authResult?.accessToken;

    if (!authResponse.ok || !accessToken) {
      return Response.json(
        {
          success: false,
          code: "AZAMPAY_AUTH_FAILED",
          provider_status: authResponse.status,
          message: "AzamPay authentication failed.",
        },
        { status: 502, headers: corsHeaders },
      );
    }

    // Step 2: Fetch official payment partners
    const partnersResponse = await fetch(
      "https://sandbox.azampay.co.tz/api/v1/Partner/GetPaymentPartners",
      {
        method: "GET",
        headers: {
          "Accept": "application/json",
          "Authorization": `Bearer ${accessToken}`,
        },
      },
    );

    const partnersResult = await partnersResponse.json();

    if (!partnersResponse.ok) {
      return Response.json(
        {
          success: false,
          code: "AZAMPAY_PARTNERS_REQUEST_FAILED",
          provider_status: partnersResponse.status,
          message: "Could not retrieve AzamPay payment partners.",
        },
        { status: 502, headers: corsHeaders },
      );
    }

    return Response.json(
      {
        success: true,
        environment: "sandbox",
        message: "AzamPay payment partners retrieved successfully.",
        partners: partnersResult,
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
