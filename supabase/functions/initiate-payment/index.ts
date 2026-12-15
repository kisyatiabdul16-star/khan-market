
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "https://kisyatiabdul16-star.github.io",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type, idempotency-key",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Vary": "Origin",
};

type JsonObject = Record<string, unknown>;

const jsonResponse = (body: JsonObject, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: {
      ...corsHeaders,
      "Content-Type": "application/json",
      "Cache-Control": "no-store",
    },
  });

function safeJson(value: unknown): JsonObject {
  return value && typeof value === "object" && !Array.isArray(value)
    ? value as JsonObject
    : {};
}

function isUuid(value: string): boolean {
  return /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i
    .test(value);
}

function normalizeTzPhone(value: string): string | null {
  let phone = value.replace(/\D/g, "");

  if (phone.startsWith("0")) {
    phone = `255${phone.slice(1)}`;
  } else if (/^[678]\d{8}$/.test(phone)) {
    phone = `255${phone}`;
  }

  return /^255[678]\d{8}$/.test(phone) ? phone : null;
}

// Reads a request/response stream without buffering unlimited data.
async function readLimitedText(
  stream: ReadableStream<Uint8Array> | null,
  maxBytes: number,
): Promise<string> {
  if (!stream) throw new Error("EMPTY_BODY");

  const reader = stream.getReader();
  const chunks: Uint8Array[] = [];
  let totalBytes = 0;

  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;

      totalBytes += value.byteLength;

      if (totalBytes > maxBytes) {
        await reader.cancel();
        throw new Error("BODY_TOO_LARGE");
      }

      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }

  const combined = new Uint8Array(totalBytes);
  let offset = 0;

  for (const chunk of chunks) {
    combined.set(chunk, offset);
    offset += chunk.byteLength;
  }

  return new TextDecoder().decode(combined);
}

async function readJsonResponse(
  response: Response,
): Promise<JsonObject | null> {
  try {
    const contentLength = Number(
      response.headers.get("content-length") ?? "0",
    );

    if (contentLength > 64 * 1024) {
      await response.body?.cancel();
      return null;
    }

    const text = await readLimitedText(response.body, 64 * 1024);

    if (!text.trim()) return null;

    return safeJson(JSON.parse(text));
  } catch {
    return null;
  }
}

function safeProviderResponse(body: JsonObject): JsonObject {
  return {
    success: body.success === true,
    transactionId:
      typeof body.transactionId === "string"
        ? body.transactionId.slice(0, 150)
        : null,
    message:
      typeof body.message === "string"
        ? body.message.slice(0, 300)
        : null,
  };
}

function getAzamPayBaseUrl(value: unknown): string | null {
  if (typeof value !== "string" || !value.trim()) return null;

  try {
    const url = new URL(value);

    if (
      url.protocol !== "https:" ||
      url.hostname !== "sandbox.azampay.co.tz" ||
      url.username ||
      url.password ||
      url.search ||
      url.hash ||
      (url.pathname !== "/" && url.pathname !== "")
    ) {
      return null;
    }

    return url.origin;
  } catch {
    return null;
  }
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (req.method !== "POST") {
    return jsonResponse({
      success: false,
      error: "Method not allowed",
    }, 405);
  }

  try {
    // 1. Core Supabase configuration.

    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");

    if (!supabaseUrl || !anonKey || !serviceKey) {
      return jsonResponse({
        success: false,
        error: "Core payment service configuration is incomplete",
      }, 500);
    }

    // 2. Authenticate the customer.

    const authorization = req.headers.get("Authorization");

    if (!authorization?.startsWith("Bearer ")) {
      return jsonResponse({
        success: false,
        error: "Authentication required",
      }, 401);
    }

    const userClient = createClient(supabaseUrl, anonKey, {
      global: {
        headers: { Authorization: authorization },
      },
      auth: {
        persistSession: false,
        autoRefreshToken: false,
      },
    });

    const { data: authData, error: authError } =
      await userClient.auth.getUser();

    if (authError || !authData.user) {
      return jsonResponse({
        success: false,
        error: "Invalid session",
      }, 401);
    }

    const customer = authData.user;

    // 3. Read request body with a strict size limit.

    const contentLength = Number(
      req.headers.get("content-length") ?? "0",
    );

    if (contentLength > 16 * 1024) {
      return jsonResponse({
        success: false,
        error: "Request body is too large",
      }, 413);
    }

    let body: JsonObject;

    try {
      const rawBody = await readLimitedText(req.body, 16 * 1024);

      if (!rawBody.trim()) {
        return jsonResponse({
          success: false,
          error: "Request body is empty",
        }, 400);
      }

      body = safeJson(JSON.parse(rawBody));
    } catch (error) {
      if (error instanceof Error && error.message === "BODY_TOO_LARGE") {
        return jsonResponse({
          success: false,
          error: "Request body is too large",
        }, 413);
      }

      return jsonResponse({
        success: false,
        error: "Request body must be valid JSON",
      }, 400);
    }

    // 4. Validate order, method and idempotency key.

    const orderId = Number(body.orderId);

    const methodCode = String(body.paymentMethod ?? "")
      .trim()
      .toLowerCase();

    const bodyKey = String(body.idempotencyKey ?? "").trim();
    const headerKey = String(
      req.headers.get("idempotency-key") ?? "",
    ).trim();

    if (bodyKey && headerKey && bodyKey !== headerKey) {
      return jsonResponse({
        success: false,
        error: "Body and header idempotency keys do not match",
      }, 400);
    }

    const idempotencyKey = bodyKey || headerKey;

    if (
      !Number.isSafeInteger(orderId) ||
      orderId <= 0 ||
      !methodCode ||
      methodCode.length > 50 ||
      !isUuid(idempotencyKey)
    ) {
      return jsonResponse({
        success: false,
        error: "Valid orderId, paymentMethod and UUID idempotencyKey are required",
      }, 400);
    }

    // 5. Create trusted server-side database client.

    const admin = createClient(supabaseUrl, serviceKey, {
      auth: {
        persistSession: false,
        autoRefreshToken: false,
      },
    });

    // 6. Verify order ownership and trusted order amount.

    const { data: order, error: orderError } = await admin
      .from("orders")
      .select(
        "id, customer_id, customer_phone, total_amount, currency, status, store_id",
      )
      .eq("id", orderId)
      .maybeSingle();

    if (orderError) {
      return jsonResponse({
        success: false,
        error: "Could not verify order",
      }, 500);
    }

    if (!order || order.customer_id !== customer.id) {
      return jsonResponse({
        success: false,
        error: "Order not found",
      }, 404);
    }

    if (!["pending", "accepted"].includes(order.status)) {
      return jsonResponse({
        success: false,
        error: "This order cannot be paid in its current status",
      }, 409);
    }

    if (!order.store_id) {
      return jsonResponse({
        success: false,
        error: "This order is not linked to a store",
      }, 409);
    }

    // Read the immutable checkout delivery quote through a service-role-only
    // database guard. The database settlement function independently locks
    // and validates the same quote before creating any financial entries.
    const { data: deliveryGuard, error: deliveryGuardError } = await admin.rpc(
      "payment_order_delivery_quote_guard",
      { p_order_id: orderId },
    );

    if (deliveryGuardError || !deliveryGuard) {
      return jsonResponse({
        success: false,
        error: "Could not verify delivery quote",
      }, 500);
    }

    const productSubtotal = Number(order.total_amount);
    const hasDeliveryQuote = deliveryGuard.has_delivery_quote === true;
    const deliveryCharge = hasDeliveryQuote
      ? Number(deliveryGuard.customer_charge)
      : 0;
    const deliveryQuoteId = hasDeliveryQuote &&
        typeof deliveryGuard.quote_id === "string"
      ? deliveryGuard.quote_id
      : null;

    if (
      order.currency !== "TZS" ||
      (hasDeliveryQuote && deliveryGuard.currency !== order.currency) ||
      !Number.isSafeInteger(productSubtotal) ||
      productSubtotal <= 0 ||
      !Number.isSafeInteger(deliveryCharge) ||
      deliveryCharge < 0
    ) {
      return jsonResponse({
        success: false,
        error: "Order and delivery amounts must be valid whole TZS amounts",
      }, 400);
    }

    const amount = productSubtotal + deliveryCharge;

    if (!Number.isSafeInteger(amount) || amount <= 0 || amount > 5_000_000) {
      return jsonResponse({
        success: false,
        error: "Total payment must be a positive whole TZS amount not exceeding 5,000,000",
      }, 400);
    }

    // 7. Normalize the phone number before idempotency comparison.

    const accountNumber = normalizeTzPhone(
      String(body.accountNumber ?? order.customer_phone ?? ""),
    );

    if (!accountNumber) {
      return jsonResponse({
        success: false,
        error: "Enter a valid Tanzania mobile number",
      }, 400);
    }

    const accountLastFour = accountNumber.slice(-4);

    // 8. Idempotency check.
    // A reused key must belong to the same order and same request details.

    const { data: sameKey, error: sameKeyError } = await admin
      .from("payment_attempts")
      .select(
        "id, order_id, payment_id, status, request_metadata",
      )
      .eq("idempotency_key", idempotencyKey)
      .maybeSingle();

    if (sameKeyError) {
      return jsonResponse({
        success: false,
        error: "Could not check payment attempt",
      }, 500);
    }

    if (sameKey) {
      if (Number(sameKey.order_id) !== orderId) {
        return jsonResponse({
          success: false,
          error: "Idempotency key was used for another order",
        }, 409);
      }

      const previousRequest = safeJson(sameKey.request_metadata);

      if (
        previousRequest.method_code !== methodCode ||
        previousRequest.account_last_four !== accountLastFour ||
        Number(previousRequest.amount) !== amount ||
        Number(previousRequest.product_subtotal) !== productSubtotal ||
        Number(previousRequest.delivery_charge) !== deliveryCharge ||
        (previousRequest.delivery_quote_id ?? null) !== deliveryQuoteId
      ) {
        return jsonResponse({
          success: false,
          error: "Idempotency key was reused with different payment or delivery details",
        }, 409);
      }

      return jsonResponse({
        success: ["pending", "succeeded"].includes(sameKey.status),
        replayed: true,
        attemptId: sameKey.id,
        paymentId: sameKey.payment_id,
        status: sameKey.status,
        message: "Existing payment attempt returned. No new checkout was submitted.",
      }, sameKey.status === "failed" ? 409 : 200);
    }

    // 9. Do not allow an order that has already been paid to be paid again.

    const { data: succeededPayment, error: succeededPaymentError } =
      await admin
        .from("payments")
        .select("id, status")
        .eq("order_id", orderId)
        .eq("status", "succeeded")
        .limit(1)
        .maybeSingle();

    if (succeededPaymentError) {
      return jsonResponse({
        success: false,
        error: "Could not verify existing payment status",
      }, 500);
    }

    if (succeededPayment) {
      return jsonResponse({
        success: false,
        code: "ORDER_ALREADY_PAID",
        paymentId: succeededPayment.id,
        status: "succeeded",
        error: "This order already has a verified successful payment",
      }, 409);
    }

    // 10. Prevent multiple active attempts for one order.

    const { data: activeAttempt, error: activeError } = await admin
      .from("payment_attempts")
      .select("id, payment_id, status")
      .eq("order_id", orderId)
      .in("status", ["created", "initiating", "pending", "succeeded"])
      .order("created_at", { ascending: false })
      .limit(1)
      .maybeSingle();

    if (activeError) {
      return jsonResponse({
        success: false,
        error: "Could not check active payment",
      }, 500);
    }

    if (activeAttempt) {
      return jsonResponse({
        success: ["pending", "succeeded"].includes(activeAttempt.status),
        existingAttempt: true,
        attemptId: activeAttempt.id,
        paymentId: activeAttempt.payment_id,
        status: activeAttempt.status,
        message: "An existing payment attempt must be resolved before another is created.",
      }, 200);
    }

    // 11. Resolve provider through the database routing engine.

    const { data: routes, error: routeError } = await admin.rpc(
      "route_payment_provider",
      {
        p_country_code: "TZ",
        p_currency_code: "TZS",
        p_payment_direction: "payin",
        p_environment: "sandbox",
        p_method_code: methodCode,
      },
    );

    if (routeError) {
      return jsonResponse({
        success: false,
        error: "Payment routing failed",
      }, 500);
    }

    const route = routes?.[0];

    if (!route || !route.deployment_id) {
      return jsonResponse({
        success: false,
        error: "No active provider is configured for this payment method",
      }, 409);
    }

    // 12. Only the AzamPay adapter is implemented here.

    if (route.provider_code !== "azampay") {
      return jsonResponse({
        success: false,
        code: "PROVIDER_ADAPTER_NOT_READY",
        error: "The selected provider does not yet have an approved checkout adapter",
        provider: route.provider_code,
      }, 409);
    }

    // 13. Load AzamPay credentials only after selecting AzamPay.

    const appName = Deno.env.get("AZAMPAY_APP_NAME");
    const clientId = Deno.env.get("AZAMPAY_CLIENT_ID");
    const clientSecret = Deno.env.get("AZAMPAY_CLIENT_SECRET");

    if (!appName || !clientId || !clientSecret) {
      return jsonResponse({
        success: false,
        error: "AzamPay configuration is incomplete",
      }, 503);
    }

    const providerMethodCode = String(
      route.provider_method_code ?? "",
    ).trim();

    const supportedAzamMethods = [
      "Airtel",
      "Halopesa",
      "Tigo",
      "Mpesa",
      "Azampesa",
    ];

    if (!supportedAzamMethods.includes(providerMethodCode)) {
      return jsonResponse({
        success: false,
        error: "AzamPay payment method mapping is missing or unsupported",
      }, 409);
    }

    // 14. Load and validate sandbox deployment.

    const { data: deployment, error: deploymentError } = await admin
      .from("payment_provider_deployments")
      .select("id, environment, api_base_url, is_active")
      .eq("id", route.deployment_id)
      .maybeSingle();

    if (deploymentError || !deployment) {
      return jsonResponse({
        success: false,
        error: "Provider deployment configuration could not be loaded",
      }, 500);
    }

    if (
      deployment.environment !== "sandbox" ||
      deployment.is_active !== true
    ) {
      return jsonResponse({
        success: false,
        error: "Provider deployment is not active in the requested environment",
      }, 409);
    }

    const apiBaseUrl = getAzamPayBaseUrl(deployment.api_base_url);

    if (!apiBaseUrl) {
      return jsonResponse({
        success: false,
        error: "AzamPay sandbox API URL is missing or invalid",
      }, 500);
    }

    // 15. Generate unique external reference.

    const externalId = `KM-${crypto.randomUUID()}`;

    // 16. Reserve the attempt before contacting the provider.

    const { data: attempt, error: attemptError } = await admin
      .from("payment_attempts")
      .insert({
        order_id: orderId,
        deployment_id: route.deployment_id,
        idempotency_key: idempotencyKey,
        status: "created",
        provider_reference: externalId,
        request_metadata: {
          method_code: methodCode,
          provider_code: route.provider_code,
          provider_method_code: providerMethodCode,
          external_id: externalId,
          currency: "TZS",
          amount,
          product_subtotal: productSubtotal,
          delivery_charge: deliveryCharge,
          delivery_quote_id: deliveryQuoteId,
          account_last_four: accountLastFour,
        },
        response_metadata: {},
      })
      .select("id")
      .single();

    if (attemptError || !attempt) {
      // Check whether another request won the same idempotency key.

      const { data: keyWinner } = await admin
        .from("payment_attempts")
        .select("id, order_id, payment_id, status, request_metadata")
        .eq("idempotency_key", idempotencyKey)
        .maybeSingle();

      if (keyWinner) {
        if (Number(keyWinner.order_id) !== orderId) {
          return jsonResponse({
            success: false,
            error: "Idempotency key was used for another order",
          }, 409);
        }

        const winnerRequest = safeJson(keyWinner.request_metadata);

        if (
          winnerRequest.method_code !== methodCode ||
          winnerRequest.account_last_four !== accountLastFour ||
          Number(winnerRequest.amount) !== amount ||
          Number(winnerRequest.product_subtotal) !== productSubtotal ||
          Number(winnerRequest.delivery_charge) !== deliveryCharge ||
          (winnerRequest.delivery_quote_id ?? null) !== deliveryQuoteId
        ) {
          return jsonResponse({
            success: false,
            error: "Idempotency key was reused with different payment or delivery details",
          }, 409);
        }

        return jsonResponse({
          success: false,
          replayed: true,
          attemptId: keyWinner.id,
          paymentId: keyWinner.payment_id,
          status: keyWinner.status,
          message: "The original request already reserved this idempotency key.",
        }, 200);
      }

      // Check whether another request reserved this order.

      const { data: winner } = await admin
        .from("payment_attempts")
        .select("id, payment_id, status")
        .eq("order_id", orderId)
        .in("status", ["created", "initiating", "pending", "succeeded"])
        .order("created_at", { ascending: false })
        .limit(1)
        .maybeSingle();

      if (winner) {
        return jsonResponse({
          success: false,
          existingAttempt: true,
          attemptId: winner.id,
          paymentId: winner.payment_id,
          status: winner.status,
          message: "Another request reserved this order. Do not submit another payment.",
        }, 200);
      }

      return jsonResponse({
        success: false,
        error: "Could not reserve payment attempt",
      }, 409);
    }

    // 17. Move attempt from created to initiating.

    const { data: initiatingAttempt, error: initiatingError } =
      await admin
        .from("payment_attempts")
        .update({ status: "initiating" })
        .eq("id", attempt.id)
        .eq("status", "created")
        .select("id")
        .maybeSingle();

    if (initiatingError || !initiatingAttempt) {
      return jsonResponse({
        success: false,
        status: "created",
        attemptId: attempt.id,
        error: "Attempt was reserved but could not enter initiating state. Reconciliation is required.",
      }, 202);
    }

    // 18. Create payment using trusted order data.

    const { data: payment, error: paymentError } = await admin
      .from("payments")
      .insert({
        order_id: orderId,
        store_id: order.store_id,
        customer_id: customer.id,
        amount,
        currency: "TZS",
        payment_method: methodCode,
        provider_reference: externalId,
        status: "pending",
      })
      .select("id")
      .single();

    if (paymentError || !payment) {
      await admin.from("payment_attempts").update({
        status: "failed",
        error_code: "PAYMENT_RECORD_CREATE_FAILED",
        error_message: "Could not create payment record",
      }).eq("id", attempt.id);

      return jsonResponse({
        success: false,
        error: "Could not create payment record",
      }, 500);
    }

    // 19. Link payment to attempt.

    const { data: linkedAttempt, error: linkError } = await admin
      .from("payment_attempts")
      .update({ payment_id: payment.id })
      .eq("id", attempt.id)
      .eq("status", "initiating")
      .select("id")
      .maybeSingle();

    if (linkError || !linkedAttempt) {
      await admin.from("payments")
        .update({ status: "failed" })
        .eq("id", payment.id);

      await admin.from("payment_attempts").update({
        status: "failed",
        error_code: "PAYMENT_LINK_FAILED",
        error_message: "Could not link payment to attempt",
      }).eq("id", attempt.id);

      return jsonResponse({
        success: false,
        error: "Could not link payment attempt",
      }, 500);
    }

    // 20. Authenticate with AzamPay sandbox.
    // Checkout has not yet been submitted at this stage.

    let accessToken = "";

    try {
      const tokenResponse = await fetch(
        "https://authenticator-sandbox.azampay.co.tz/AppRegistration/GenerateToken",
        {
          method: "POST",
          headers: {
            "Content-Type": "application/json",
          },
          body: JSON.stringify({
            appName,
            clientId,
            clientSecret,
          }),
          signal: AbortSignal.timeout(20000),
        },
      );

      const tokenBody = await readJsonResponse(tokenResponse);

      accessToken = String(
        safeJson(tokenBody?.data).accessToken ??
          tokenBody?.accessToken ??
          "",
      );

      if (!tokenResponse.ok || !accessToken) {
        await admin.from("payments")
          .update({ status: "failed" })
          .eq("id", payment.id);

        await admin.from("payment_attempts").update({
          status: "failed",
          error_code: "AZAMPAY_AUTH_FAILED",
          error_message: "AzamPay authentication failed before checkout",
          response_metadata: {
            authentication_http_status: tokenResponse.status,
          },
        }).eq("id", attempt.id);

        return jsonResponse({
          success: false,
          status: "failed",
          attemptId: attempt.id,
          error: "AzamPay authentication failed",
        }, 502);
      }
    } catch {
      await admin.from("payments")
        .update({ status: "failed" })
        .eq("id", payment.id);

      await admin.from("payment_attempts").update({
        status: "failed",
        error_code: "AZAMPAY_AUTH_ERROR",
        error_message: "AzamPay authentication request failed before checkout",
      }).eq("id", attempt.id);

      return jsonResponse({
        success: false,
        status: "failed",
        attemptId: attempt.id,
        error: "Could not authenticate with AzamPay",
      }, 502);
    }

    // 21. Submit checkout.
    // A timeout or uncertain response must not trigger another checkout.

    let checkoutResponse: Response;

    try {
      checkoutResponse = await fetch(
        `${apiBaseUrl}/azampay/mno/checkout`,
        {
          method: "POST",
          headers: {
            Authorization: `Bearer ${accessToken}`,
            "Content-Type": "application/json",
          },
          body: JSON.stringify({
            accountNumber,
            amount,
            currency: "TZS",
            externalId,
            provider: providerMethodCode,
          }),
          signal: AbortSignal.timeout(30000),
        },
      );
    } catch {
      await admin.from("payment_attempts").update({
        error_code: "AZAMPAY_CHECKOUT_UNCERTAIN",
        error_message: "Checkout outcome is uncertain; reconciliation required",
      }).eq("id", attempt.id);

      return jsonResponse({
        success: false,
        status: "initiating",
        attemptId: attempt.id,
        paymentId: payment.id,
        message: "Checkout outcome is uncertain. Do not retry or pay again until reconciled.",
      }, 202);
    }

    const checkoutBody = await readJsonResponse(checkoutResponse);

    // 22. Unreadable or non-success HTTP response is uncertain.

    if (!checkoutBody || !checkoutResponse.ok) {
      await admin.from("payment_attempts").update({
        error_code: "AZAMPAY_HTTP_RESPONSE_UNCERTAIN",
        error_message: "Provider response requires reconciliation",
        response_metadata: {
          http_status: checkoutResponse.status,
          response_received: checkoutBody !== null,
          provider_response: checkoutBody
            ? safeProviderResponse(checkoutBody)
            : {},
        },
      }).eq("id", attempt.id);

      return jsonResponse({
        success: false,
        status: "initiating",
        attemptId: attempt.id,
        paymentId: payment.id,
        message: "Provider response requires reconciliation before retrying.",
        providerHttpStatus: checkoutResponse.status,
      }, 202);
    }

    const sanitizedResponse = safeProviderResponse(checkoutBody);

    // 23. Explicit provider rejection.

    if (checkoutBody.success !== true) {
      await admin.from("payments")
        .update({ status: "failed" })
        .eq("id", payment.id);

      await admin.from("payment_attempts").update({
        status: "failed",
        error_code: "AZAMPAY_CHECKOUT_REJECTED",
        error_message: "AzamPay explicitly rejected the checkout request",
        response_metadata: sanitizedResponse,
      }).eq("id", attempt.id);

      return jsonResponse({
        success: false,
        status: "failed",
        attemptId: attempt.id,
        paymentId: payment.id,
        message: "AzamPay did not accept the payment request",
      }, 502);
    }

    // 24. Provider accepted the request.
    // This is NOT proof that money has been received.

    const { data: pendingAttempt, error: pendingUpdateError } =
      await admin
        .from("payment_attempts")
        .update({
          status: "pending",
          response_metadata: sanitizedResponse,
          error_code: null,
          error_message: null,
        })
        .eq("id", attempt.id)
        .eq("status", "initiating")
        .select("id")
        .maybeSingle();

    if (pendingUpdateError || !pendingAttempt) {
      return jsonResponse({
        success: false,
        status: "initiating",
        attemptId: attempt.id,
        paymentId: payment.id,
        message: "Provider accepted the request, but local state update failed. Reconciliation is required.",
      }, 202);
    }

    return jsonResponse({
      success: true,
      status: "pending",
      attemptId: attempt.id,
      paymentId: payment.id,
      externalId,
      message: "Payment request accepted. Customer must approve it on their phone.",
    }, 200);

  } catch {
    return jsonResponse({
      success: false,
      error: "Unexpected payment initiation error",
    }, 500);
  }
});
