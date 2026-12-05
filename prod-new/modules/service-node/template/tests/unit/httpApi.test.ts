// verifies: units_ledger/write_authn, units_ledger/http_surface
import { describe, expect, it } from "vitest";

import { Api, MAX_BODY_BYTES } from "../../src/adapters/inbound/httpApi.ts";
import { MemoryStore } from "../../src/adapters/outbound/memoryStore.ts";
import { LedgerService } from "../../src/app/ledgerService.ts";
import { counterIds, fixedClock, RecordingRecorder } from "../support/fakes.ts";

const TOKEN = "t".repeat(32);
const auth = { authorization: `Bearer ${TOKEN}`, "content-type": "application/json" };
const enc = (text: string): Uint8Array => new TextEncoder().encode(text);

function make(ready = () => true) {
  const service = new LedgerService(
    new MemoryStore(),
    fixedClock,
    counterIds(),
    new RecordingRecorder(),
  );
  return new Api(service, () => "metrics\n", TOKEN, ready);
}
const post = (api: Api, path: string, body: string, headers: Record<string, string> = auth) =>
  api.handle("POST", path, headers, enc(body));

describe("Api", () => {
  it("deposit then read the balance", () => {
    const api = make();
    expect(post(api, "/v1/deposits", '{"amount":"10.5"}').status).toBe(200);
    const out = api.handle("GET", "/v1/balance", {}, new Uint8Array());
    expect(JSON.parse(out.body)).toEqual({ balance: "10.50" });
  });

  it("writes without the exact bearer token are refused and do nothing", () => {
    const api = make();
    for (const authorization of [
      undefined,
      "Bearer nope",
      `Bearer ${TOKEN}x`,
      TOKEN,
      `bearer ${TOKEN} `,
    ]) {
      const headers: Record<string, string> = { "content-type": "application/json" };
      if (authorization !== undefined) headers.authorization = authorization;
      expect(post(api, "/v1/deposits", '{"amount":"1"}', headers).status).toBe(401);
    }
    expect(JSON.parse(api.handle("GET", "/v1/balance", {}, enc("")).body)).toEqual({
      balance: "0.00",
    });
  });

  it("an overdraft is a 409 and an unknown route a 404", () => {
    const api = make();
    expect(post(api, "/v1/withdrawals", '{"amount":"1"}').status).toBe(409);
    expect(api.handle("GET", "/nope", {}, enc("")).status).toBe(404);
    expect(api.handle("DELETE", "/v1/balance", {}, enc("")).status).toBe(405);
  });

  it("bounds: an oversize body, a wrong content type and a token in the query are refused", () => {
    const api = make();
    expect(
      post(api, "/v1/deposits", JSON.stringify({ amount: "1", id: "x".repeat(MAX_BODY_BYTES) }))
        .status,
    ).toBe(413);
    expect(
      post(api, "/v1/deposits", '{"amount":"1"}', { ...auth, "content-type": "text/plain" }).status,
    ).toBe(415);
    expect(api.handle("GET", "/healthz?access_token=abc", {}, enc("")).status).toBe(400);
  });

  it.each([
    ['{"amount":"1","amount":"2"}', "duplicate key"],
    ['{"amount":"1","extra":1}', "unknown field"],
    ['{"amount":1}', "number amount"],
    ['{"amount":"1"} x', "trailing data"],
    ['{"amount":"1","id":{"a":{"b":{"c":1}}}}', "nesting"],
    ['{"amount":NaN}', "NaN"],
    ["[]", "array"],
    ["", "empty"],
  ])("strictness: %s (%s) is a 400", (body) => {
    expect(post(make(), "/v1/deposits", body).status).toBe(400);
  });

  it("strictness: invalid UTF-8 is a 400", () => {
    const out = make().handle("POST", "/v1/deposits", auth, Uint8Array.of(0x7b, 0xff, 0x7d));
    expect(out.status).toBe(400);
  });

  it("a bad amount carries a fixed error code and never an internal message", () => {
    const out = post(make(), "/v1/deposits", '{"amount":"1.234"}');
    expect(out).toMatchObject({ status: 400, body: '{"error":"invalid_amount"}' });
  });

  it("/readyz is 503 while draining, /healthz stays 200", () => {
    let ready = true;
    const api = make(() => ready);
    expect(api.handle("GET", "/readyz", {}, enc("")).status).toBe(200);
    ready = false;
    expect(api.handle("GET", "/readyz", {}, enc("")).status).toBe(503);
    expect(api.handle("GET", "/healthz", {}, enc("")).status).toBe(200);
  });
});
