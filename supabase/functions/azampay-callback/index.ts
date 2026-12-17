/*
 * SOURCE RECOVERY NOTE
 * Recovered on 2026-12-17 from the active Supabase deployment.
 * Deployed function version: 5
 * Supabase function id: 17039736-f9a1-418a-940b-1075c662fedf
 * Deployment bundle SHA-256 (ezbr_sha256): 939f5e927adafcd1fd585c64897349c261ce89fab4ca0d419618bbf5d1bf0f0b
 * This is recovered deployed source, not proof of the original authoring history.
 * Review and test before modifying or redeploying.
 */

import { createClient } from "npm:@supabase/supabase-js@2";

const responseHeaders = {
  "Content-Type": "application/json",
  "Cache-Control": "no-store",
  "Access-Control-Allow-Origin": "https://kisyatiabdul16-star.github.io",
  "Access-Control-Allow-Headers": "content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Vary": "Origin",
};

type JsonObject = Record<string, unknown>;

function jsonResponse(body: JsonObject, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: responseHeaders,
  });
}

async function readLimitedBody(
  stream: ReadableStream<Uint8Array> | null,
  maxBytes: number,
): Promise<string> {
  if (!stream) throw new Error("EMPTY_BODY");

  const reader = stream.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;

  try {
    while (true) {
      const { done, value } = await reader.read();

      if (done) break;

      total += value.byteLength;

      if (total > maxBytes) {
        await reader.cancel();
        throw new Error("BODY_TOO_LARGE");
      }

      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }

  const result = new Uint8Array(total);
  let offset = 0;

  for (const chunk of chunks) {
    result.set(chunk, offset);
    offset += chunk.length;
  }

  return new TextDecoder().decode(result);
}

function sanitizePayload(value: unknown, depth = 0): unknown {
  if (depth > 8) return "[MAX_DEPTH]";

  if (Array.isArray(value)) {
    return value.slice(0, 100).map((item) =>
      sanitizePayload(item, depth + 1)
    );
  }

  if (!value || typeof value !== "object") {
    if (typeof value === "string") return value.slice(0, 8192);
    return value;
  }

  const output: JsonObject = {};

  for (const [key, item] of Object.entries(value)) {
    const normalizedKey = key.toLowerCase().replace(/[^a-z0-9]/g, "");

    const sensitive =
      normalizedKey.includes("password") ||
      normalizedKey.includes("secret") ||
      normalizedKey.includes("token") ||
      normalizedKey.includes("authorization") ||
      normalizedKey.includes("apikey") ||
      normalizedKey.includes("clientid") ||
      normalizedKey.includes("accountnumber") ||
      normalizedKey.includes("msisdn") ||
      normalizedKey.includes("phonenumber") ||
      normalizedKey.includes("customerphone") ||
      normalizedKey === "email" ||
      normalizedKey === "username";

    if (sensitive) continue;

    output[key] = sanitizePayload(item, depth + 1);
  }

  return output;
}

function validExternalReference(value: string): boolean {
  return /^KM-[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i
    .test(value);
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: responseHeaders });
  }

  if (req.method !== "POST") {
    return jsonResponse({
      success: false,
      code: "METHOD_NOT_ALLOWED",
    }, 405);
  }

  try {
    // 1. Server configuration.

    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");

    if (!supabaseUrl || !serviceRoleKey) {
      return jsonResponse({
        success: false,
        code: "SERVER_CONFIGURATION_ERROR",
      }, 500);
    }

    // 2. Request size protection.

    const contentLength = Number(
      req.headers.get("content-length") ?? "0",
    );

    if (contentLength > 64 * 1024) {
      return jsonResponse({
        success: false,
        code: "PAYLOAD_TOO_LARGE",
      }, 413);
    }

    let payload: JsonObject;

    try {
      const rawBody = await readLimitedBody(req.body, 64 * 1024);

      if (!rawBody.trim()) {
        return jsonResponse({
          success: false,
          code: "EMPTY_CALLBACK",
        }, 400);
      }

      const parsed: unknown = JSON.parse(rawBody);

      if (
        !parsed ||
        typeof parsed !== "object" ||
        Array.isArray(parsed)
      ) {
        return jsonResponse({
          success: false,
          code: "INVALID_CALLBACK",
        }, 400);
      }

      payload = parsed as JsonObject;
    } catch (error) {
      if (
        error instanceof Error &&
        error.message === "BODY_TOO_LARGE"
      ) {
        return jsonResponse({
          success: false,
          code: "PAYLOAD_TOO_LARGE",
        }, 413);
      }

      return jsonResponse({
        success: false,
        code: "INVALID_CALLBACK_JSON",
      }, 400);
    }

    // 3. Validate callback fields.

    const externalReference = String(
      payload.externalreference ?? "",
    ).trim();

    const transactionStatus = String(
      payload.transactionstatus ?? "",
    ).trim();

    const transactionId = String(
      payload.transid ?? "",
    ).trim();

    const utilityReference = String(
      payload.utilityref ?? "",
    ).trim();

    const callbackAmount = Number(payload.amount);

    if (
      !validExternalReference(externalReference) ||
      !transactionStatus ||
      transactionStatus.length > 50 ||
      !transactionId ||
      transactionId.length > 150 ||
      !utilityReference ||
      utilityReference.length > 150 ||
      !Number.isSafeInteger(callbackAmount) ||
      callbackAmount <= 0
    ) {
      return jsonResponse({
        success: false,
        code: "INVALID_CALLBACK_FIELDS",
      }, 400);
    }

    // 4. Database connection.

    const supabase = createClient(
      supabaseUrl,
      serviceRoleKey,
      {
        auth: {
          persistSession: false,
          autoRefreshToken: false,
        },
      },
    );

    // 5. Find payment attempt.

    const { data: attempts, error: attemptError } = await supabase
      .from("payment_attempts")
      .select("id, payment_id, provider_reference, deployment_id")
      .eq("provider_reference", externalReference)
      .limit(2);

    if (attemptError) {
      console.error("Attempt lookup failed:", attemptError.message);

      return jsonResponse({
        success: false,
        code: "ATTEMPT_LOOKUP_FAILED",
      }, 500);
    }

    let matchedAttemptId: string | null = null;
    let matchedPaymentId: string | null = null;

    let processingStatus = "unmatched";
    let errorMessage: string | null =
      "No unique payment attempt found.";

    // 6. Match the attempt to AzamPay deployment.

    if (attempts && attempts.length > 1) {
      processingStatus = "duplicate_reference";
      errorMessage =
        "More than one payment attempt has this reference.";
    } else if (attempts && attempts.length === 1) {
      const attempt = attempts[0];

      if (!attempt.deployment_id) {
        processingStatus = "unmatched";
        errorMessage =
          "Payment attempt has no provider deployment.";
      } else {
        const { data: deployment, error: deploymentError } =
          await supabase
            .from("payment_provider_deployments")
            .select("id, provider_id")
            .eq("id", attempt.deployment_id)
            .maybeSingle();

        if (deploymentError) {
          console.error(
            "Deployment lookup failed:",
            deploymentError.message,
          );

          return jsonResponse({
            success: false,
            code: "DEPLOYMENT_LOOKUP_FAILED",
          }, 500);
        }

        if (!deployment) {
          processingStatus = "unmatched";
          errorMessage = "Provider deployment was not found.";
        } else {
          const { data: provider, error: providerError } =
            await supabase
              .from("payment_providers")
              .select("provider_code")
              .eq("id", deployment.provider_id)
              .maybeSingle();

          if (providerError) {
            console.error(
              "Provider lookup failed:",
              providerError.message,
            );

            return jsonResponse({
              success: false,
              code: "PROVIDER_LOOKUP_FAILED",
            }, 500);
          }

          if (!provider || provider.provider_code !== "azampay") {
            processingStatus = "unmatched";
            errorMessage =
              "Payment attempt does not belong to AzamPay.";
          } else if (!attempt.payment_id) {
            processingStatus = "unmatched";
            errorMessage =
              "Payment attempt has no linked payment.";
          } else {
            // 7. Check payment and exact TZS amount.

            const { data: payment, error: paymentError } =
              await supabase
                .from("payments")
                .select(
                  "id, amount, currency, provider_reference",
                )
                .eq("id", attempt.payment_id)
                .maybeSingle();

            if (paymentError) {
              console.error(
                "Payment lookup failed:",
                paymentError.message,
              );

              return jsonResponse({
                success: false,
                code: "PAYMENT_LOOKUP_FAILED",
              }, 500);
            }

            if (
              payment &&
              payment.provider_reference === externalReference &&
              payment.currency === "TZS"
            ) {
              const expectedAmount = Number(payment.amount);

              if (
                Number.isSafeInteger(expectedAmount) &&
                expectedAmount === callbackAmount
              ) {
                matchedAttemptId = attempt.id;
                matchedPaymentId = payment.id;
                processingStatus = "matched_unverified";
                errorMessage = null;
              } else {
                processingStatus = "amount_mismatch";
                errorMessage =
                  "Callback amount does not match payment amount.";
              }
            } else {
              processingStatus = "unmatched";
              errorMessage =
                "Payment record could not be matched.";
            }
          }
        }
      }
    }

    // 8. Sanitize callback data.

    const safePayload = sanitizePayload(payload);

    // 9. Store callback without verifying or settling.

    const { data: insertedEvent, error: insertError } =
      await supabase
        .from("azampay_callback_events")
        .insert({
          provider: "azampay",
          external_reference: externalReference,
          provider_transaction_id: transactionId,
          transaction_status: transactionStatus,
          payload: safePayload,
          verification_status: "not_verified",
          processing_status: processingStatus,
          payment_attempt_id: matchedAttemptId,
          payment_id: matchedPaymentId,
          matched_at: matchedAttemptId
            ? new Date().toISOString()
            : null,
          error_message: errorMessage,
        })
        .select("id")
        .single();

    // 10. Duplicate callback protection.

    if (insertError) {
      if (insertError.code === "23505") {
        const { data: existingEvent, error: existingError } =
          await supabase
            .from("azampay_callback_events")
            .select(
              "id, external_reference, processing_status, verification_status",
            )
            .eq("provider", "azampay")
            .eq("provider_transaction_id", transactionId)
            .maybeSingle();

        if (existingError) {
          console.error(
            "Duplicate lookup failed:",
            existingError.message,
          );

          return jsonResponse({
            success: false,
            code: "DUPLICATE_LOOKUP_FAILED",
          }, 500);
        }

        if (
          existingEvent &&
          existingEvent.external_reference === externalReference
        ) {
          return jsonResponse({
            success: true,
            message: "Duplicate callback safely ignored.",
            duplicate: true,
            existing_event_id: existingEvent.id,
            matching: existingEvent.processing_status,
            verification: "NOT_VERIFIED",
            settlement: "NOT_EXECUTED",
          }, 200);
        }

        return jsonResponse({
          success: false,
          code: "TRANSACTION_REFERENCE_CONFLICT",
          verification: "NOT_VERIFIED",
          settlement: "NOT_EXECUTED",
        }, 409);
      }

      console.error(
        "Callback storage failed:",
        insertError.message,
      );

      return jsonResponse({
        success: false,
        code: "CALLBACK_STORAGE_FAILED",
      }, 500);
    }

    if (!insertedEvent) {
      return jsonResponse({
        success: false,
        code: "CALLBACK_STORAGE_FAILED",
      }, 500);
    }

    // 11. Security boundary:
    // No payment update.
    // No seller wallet credit.
    // No 5% commission.
    // No journal posting.
    // RSA verification must happen in a separate trusted verifier.

    return jsonResponse({
      success: true,
      message: "Callback received and stored for verification.",
      event_id: insertedEvent.id,
      duplicate: false,
      matching: processingStatus,
      verification: "NOT_VERIFIED",
      settlement: "NOT_EXECUTED",
    }, 200);

  } catch (error) {
    console.error(
      "Callback processing error:",
      error instanceof Error ? error.message : "Unknown error",
    );

    return jsonResponse({
      success: false,
      code: "CALLBACK_PROCESSING_ERROR",
    }, 500);
  }
});
