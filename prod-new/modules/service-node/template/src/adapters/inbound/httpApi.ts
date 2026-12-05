// A framework-free HTTP API: `Api.handle` maps (method, url, headers, body) to a Response. Writes
// need a bearer token (compared in constant time); the body is size-capped and strictly parsed;
// amounts are decimal strings. Transport-agnostic and fully unit-testable.
import { createHash, timingSafeEqual } from "node:crypto";
import { z } from "zod";

import type { LedgerService } from "../../app/ledgerService.ts";
import {
  AmountLimitExceeded,
  InsufficientFunds,
  InvalidAmount,
  InvalidEvent,
} from "../../domain/errors.ts";
import { JsonError, parseStrictJson } from "./strictJson.ts";

export const MAX_BODY_BYTES = 4096;
export const ROUTES: ReadonlySet<string> = new Set([
  "/healthz",
  "/readyz",
  "/metrics",
  "/v1/balance",
  "/v1/deposits",
  "/v1/withdrawals",
]);
const FORBIDDEN_QUERY_KEYS = new Set(["token", "access_token"]);

export interface Response {
  readonly status: number;
  readonly body: string;
  readonly contentType: string;
}

const JSON_TYPE = "application/json";
const json = (status: number, payload: Record<string, string>): Response => ({
  status,
  body: JSON.stringify(payload),
  contentType: JSON_TYPE,
});
const fail = (status: number, code: string): Response => json(status, { error: code });

const command = z.strictObject({
  amount: z.string(),
  id: z.string().optional(),
});

function sha256(text: string): Buffer {
  return createHash("sha256").update(text).digest();
}

export class Api {
  readonly #service: LedgerService;
  readonly #metricsText: () => string;
  readonly #isReady: () => boolean;
  readonly #token: Buffer;

  constructor(
    service: LedgerService,
    metricsText: () => string,
    apiToken: string,
    isReady: () => boolean = () => true,
  ) {
    this.#service = service;
    this.#metricsText = metricsText;
    this.#isReady = isReady;
    this.#token = sha256(apiToken);
  }

  handle(
    method: string,
    url: string,
    headers: Readonly<Record<string, string | undefined>>,
    body: Uint8Array,
  ): Response {
    const [path = "", query = ""] = url.split("?", 2);
    if (!ROUTES.has(path)) return fail(404, "not_found");
    for (const key of new URLSearchParams(query).keys()) {
      if (FORBIDDEN_QUERY_KEYS.has(key.toLowerCase())) return fail(400, "secret_in_query");
    }
    const write = path === "/v1/deposits" || path === "/v1/withdrawals";
    if (write) {
      return method === "POST" ? this.#write(path, headers, body) : fail(405, "method_not_allowed");
    }
    if (method !== "GET") return fail(405, "method_not_allowed");
    switch (path) {
      case "/healthz":
        return json(200, { status: "ok" });
      case "/readyz":
        return this.#isReady() ? json(200, { status: "ready" }) : fail(503, "draining");
      case "/metrics":
        return { status: 200, body: this.#metricsText(), contentType: "text/plain; version=0.0.4" };
      default:
        return json(200, { balance: this.#service.balance().format() });
    }
  }

  #authorized(headers: Readonly<Record<string, string | undefined>>): boolean {
    const match = /^Bearer ([^\s]+)$/.exec(headers.authorization ?? "");
    const presented = sha256(match?.[1] ?? "");
    // equal-length digests: the comparison is constant-time and leaks no length
    return timingSafeEqual(presented, this.#token) && match !== null;
  }

  #write(
    path: string,
    headers: Readonly<Record<string, string | undefined>>,
    body: Uint8Array,
  ): Response {
    if (!this.#authorized(headers)) return fail(401, "unauthorized");
    if (body.length > MAX_BODY_BYTES) return fail(413, "body_too_large");
    if (!(headers["content-type"] ?? "").toLowerCase().startsWith(JSON_TYPE)) {
      return fail(415, "unsupported_media_type");
    }
    let parsed: z.infer<typeof command>;
    try {
      const result = command.safeParse(parseStrictJson(body));
      if (!result.success) return fail(400, "invalid_request");
      parsed = result.data;
    } catch (error) {
      if (error instanceof JsonError) return fail(400, "invalid_json");
      throw error;
    }
    try {
      const receipt =
        path === "/v1/deposits"
          ? this.#service.deposit(parsed.amount, parsed.id)
          : this.#service.withdraw(parsed.amount, parsed.id);
      return json(200, {
        id: receipt.eventId,
        outcome: receipt.outcome,
        balance: receipt.balance.format(),
      });
    } catch (error) {
      if (error instanceof InsufficientFunds) return fail(409, "insufficient_funds");
      if (error instanceof AmountLimitExceeded) return fail(400, "amount_limit_exceeded");
      if (error instanceof InvalidAmount) return fail(400, "invalid_amount");
      if (error instanceof InvalidEvent) return fail(400, "invalid_event");
      throw error;
    }
  }
}
