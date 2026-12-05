// verifies: implemented/http_hardening
import { connect } from "node:net";
import type { Server } from "node:http";
import { afterEach, describe, expect, it } from "vitest";

import { Api } from "../../src/adapters/inbound/httpApi.ts";
import { createHttpServer, type Timeouts } from "../../src/adapters/inbound/httpServer.ts";
import { MemoryStore } from "../../src/adapters/outbound/memoryStore.ts";
import { LedgerService } from "../../src/app/ledgerService.ts";
import { counterIds, fixedClock, RecordingRecorder } from "../support/fakes.ts";

const FAST: Timeouts = {
  headersTimeout: 800,
  requestTimeout: 5_000,
  keepAliveTimeout: 1_000,
  maxRequestsPerSocket: 100,
  connectionsCheckingInterval: 200,
};
const servers: Server[] = [];

async function start(): Promise<number> {
  const service = new LedgerService(
    new MemoryStore(),
    fixedClock,
    counterIds(),
    new RecordingRecorder(),
  );
  const server = createHttpServer(
    new Api(service, () => "", "h".repeat(32)),
    () => undefined,
    FAST,
  );
  servers.push(server);
  await new Promise<void>((resolve) => server.listen(0, "127.0.0.1", resolve));
  const address = server.address();
  return typeof address === "object" && address !== null ? address.port : 0;
}

/** Send raw bytes, collect everything until the server closes the socket. */
function raw(port: number, payload: string, hold = false): Promise<{ text: string; ms: number }> {
  return new Promise((resolve) => {
    const started = Date.now();
    const chunks: Buffer[] = [];
    const socket = connect(port, "127.0.0.1", () => {
      socket.write(payload);
      if (!hold) socket.end();
    });
    socket.on("data", (d: Buffer) => chunks.push(d));
    socket.on("close", () => {
      resolve({ text: Buffer.concat(chunks).toString("latin1"), ms: Date.now() - started });
    });
  });
}

afterEach(async () => {
  for (const server of servers.splice(0)) {
    await new Promise<void>((resolve) => {
      server.close(() => {
        resolve();
      });
      server.closeAllConnections();
    });
  }
});

describe("http hardening", () => {
  it("control: a complete request on the same server is answered 200", async () => {
    const port = await start();
    const out = await raw(port, "GET /healthz HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n");
    expect(out.text.startsWith("HTTP/1.1 200")).toBe(true);
  });

  it("slowloris: partial headers are answered 408 and the socket closes within headersTimeout + 1 s", async () => {
    const port = await start();
    const out = await raw(port, "GET /healthz HTTP/1.1\r\nHost: x\r\n", true); // never finishes the header block
    expect(out.text.startsWith("HTTP/1.1 408")).toBe(true);
    expect(out.ms).toBeLessThan(FAST.headersTimeout + 1_000);
    expect(out.ms).toBeGreaterThanOrEqual(FAST.headersTimeout - 100); // not refused early: the timeout did it
  });

  it("a malformed request line is a 400 and the connection closes", async () => {
    const port = await start();
    const out = await raw(port, "NOT A VALID REQUEST\r\n\r\n");
    expect(out.text.startsWith("HTTP/1.1 400")).toBe(true);
    expect(out.text.toLowerCase()).toContain("connection: close");
  });

  it("an oversize header block is refused with a 4xx, never served", async () => {
    const port = await start();
    const out = await raw(
      port,
      `GET /healthz HTTP/1.1\r\nHost: x\r\nX-Big: ${"a".repeat(20_000)}\r\n\r\n`,
    );
    expect(out.text).toMatch(/^HTTP\/1.1 (400|431)/);
  });

  it("a bare LF header terminator (smuggling shape) is refused when the parser is strict", async () => {
    const port = await start();
    const out = await raw(port, "GET /healthz HTTP/1.1\nHost: x\n\n");
    expect(out.text.startsWith("HTTP/1.1 200")).toBe(false);
  });
});
