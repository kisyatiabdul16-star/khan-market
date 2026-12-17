/*
 * SOURCE RECOVERY NOTE
 * Recovered on 2026-12-17 from the active Supabase deployment.
 * Deployed function version: 8
 * Supabase function id: c714803d-2e3d-4296-baa7-d5876912f54a
 * Deployment bundle SHA-256 (ezbr_sha256): 2967daea467365a0e8b09cb1f8758f82004a8bf177c6f75e91a988ed7c9d5eb3
 * This is recovered deployed source, not proof of the original authoring history.
 * Review and test before modifying or redeploying.
 */

import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { withSupabase } from "jsr:@supabase/server@^1";

console.info("Khan Market Payment Engine initialized");

export default {
  fetch: withSupabase(
    { auth: "none" },
    async (req, ctx) => {
      if (req.method !== "POST") {
        return Response.json(
          { error: "Method not allowed" },
          { status: 405 }
        );
      }

      return Response.json(
        {
          success: false,
          code: "PAYMENT_PROVIDER_NOT_CONFIGURED",
          message:
            "Payment verification is not enabled yet."
        },
        { status: 503 }
      );
    }
  ),
};
