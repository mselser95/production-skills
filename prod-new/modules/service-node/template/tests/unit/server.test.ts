// verifies: units_ledger/http_surface
import type { Server } from "node:http";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { Api } from "../../src/adapters/inbound/httpApi.ts";
import { createHttpServer, TIMEOUTS } from "../../src/adapters/inbound/httpServer.ts";
import { MemoryStore } from "../../src/adapters/outbound/memoryStore.ts";
import { LedgerService } from "../../src/app/ledgerService.ts";
import { MetricsRecorder } from "../../src/platform/observability.ts";
import { counterIds, fixedClock } from "../support/fakes.ts";

const TOKEN = "s".repeat(32);
let server: Server;
let base = "";

beforeAll(async () => {
  const recorder = new MetricsRecorder();
  const service = new LedgerService(new MemoryStore(), fixedClock, counterIds(), recorder);
  server = createHttpServer(new Api(service, () => recorder.render(), TOKEN), () => undefined);
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  const address = server.address();
  base = `http://127.0.0.1:${String(typeof address === "object" && address !== null ? address.port : 0)}`;
});

afterAll(async () => {
  await new Promise<void>((resolve) => {
    server.close(() => {
      resolve();
    });
    server.closeAllConnections();
  });
});

describe("http server", () => {
  it("sets every documented timeout explicitly", () => {
    expect(server.headersTimeout).toBe(TIMEOUTS.headersTimeout);
    expect(server.requestTimeout).toBe(TIMEOUTS.requestTimeout);
    expect(server.keepAliveTimeout).toBe(TIMEOUTS.keepAliveTimeout);
  });

  it("answers /healthz with hardening headers", async () => {
    const res = await fetch(`${base}/healthz`);
    expect(res.status).toBe(200);
    expect(res.headers.get("cache-control")).toBe("no-store");
    expect(res.headers.get("x-content-type-options")).toBe("nosniff");
    expect(res.headers.get("x-powered-by")).toBeNull();
  });

  it("serves a deposit and then the metrics it caused", async () => {
    const res = await fetch(`${base}/v1/deposits`, {
      method: "POST",
      headers: { authorization: `Bearer ${TOKEN}`, "content-type": "application/json" },
      body: '{"amount":"3.00"}',
    });
    expect(res.status).toBe(200);
    const text = await (await fetch(`${base}/metrics`)).text();
    expect(text).toContain('svc_commands_total{command="deposit",outcome="applied"} 1');
    expect(text).toContain("svc_ledger_balance_minor 300");
  });

  it("refuses an oversize body with 413 before reading it all", async () => {
    const res = await fetch(`${base}/v1/deposits`, {
      method: "POST",
      headers: { authorization: `Bearer ${TOKEN}`, "content-type": "application/json" },
      body: "x".repeat(100_000),
    });
    expect(res.status).toBe(413);
  });
});
