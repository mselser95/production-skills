// The node:http transport. Every hardening knob Node documents is set explicitly, the body is
// capped while it streams, and nothing but a fixed error envelope ever reaches a client.
import { createServer, type IncomingMessage, type Server, type ServerResponse } from "node:http";

import { type Api, MAX_BODY_BYTES } from "./httpApi.ts";

export interface Timeouts {
  readonly headersTimeout: number;
  readonly requestTimeout: number;
  readonly keepAliveTimeout: number;
  readonly maxRequestsPerSocket: number;
  /** How often Node scans connections for expired header/request timeouts (default 30 s: too lax). */
  readonly connectionsCheckingInterval: number;
}

export const TIMEOUTS: Timeouts = {
  headersTimeout: 10_000,
  requestTimeout: 30_000,
  keepAliveTimeout: 5_000,
  maxRequestsPerSocket: 1000,
  connectionsCheckingInterval: 1_000,
};

function send(res: ServerResponse, status: number, body: string, contentType: string): void {
  res.writeHead(status, {
    "content-type": contentType,
    "content-length": Buffer.byteLength(body),
    "cache-control": "no-store",
    "x-content-type-options": "nosniff",
  });
  res.end(body);
}

function readBody(req: IncomingMessage): Promise<Uint8Array | undefined> {
  return new Promise((resolve, reject) => {
    const chunks: Buffer[] = [];
    let size = 0;
    req.on("data", (chunk: Buffer) => {
      size += chunk.length;
      if (size > MAX_BODY_BYTES + 1) {
        chunks.length = 0;
        req.pause();
        resolve(undefined); // too large: stop reading, the caller answers 413
        return;
      }
      chunks.push(chunk);
    });
    req.on("end", () => {
      resolve(Buffer.concat(chunks));
    });
    req.on("error", reject);
  });
}

export function createHttpServer(
  api: Api,
  onError: (error: unknown) => void,
  timeouts: Timeouts = TIMEOUTS,
): Server {
  const options = {
    insecureHTTPParser: false,
    maxHeaderSize: 8192,
    connectionsCheckingInterval: timeouts.connectionsCheckingInterval,
  };
  const server = createServer(options, (req, res) => {
    void (async () => {
      try {
        const body = await readBody(req);
        const headers: Record<string, string | undefined> = {};
        for (const [key, value] of Object.entries(req.headers)) {
          headers[key] = Array.isArray(value) ? value.join(",") : value;
        }
        if (body === undefined) {
          res.setHeader("connection", "close");
          send(res, 413, '{"error":"body_too_large"}', "application/json");
          return;
        }
        const out = api.handle(req.method ?? "", req.url ?? "", headers, body);
        send(res, out.status, out.body, out.contentType);
      } catch (error) {
        onError(error); // the detail goes to the log, never to the client
        send(res, 500, '{"error":"internal"}', "application/json");
      }
    })();
  });
  server.headersTimeout = timeouts.headersTimeout;
  server.requestTimeout = timeouts.requestTimeout;
  server.keepAliveTimeout = timeouts.keepAliveTimeout;
  server.maxRequestsPerSocket = timeouts.maxRequestsPerSocket;
  // A timed-out request gets 408, any other malformed request 400; both close the connection.
  server.on("clientError", (error, socket) => {
    if (!socket.writable) {
      socket.destroy();
      return;
    }
    const timedOut = "code" in error && error.code === "ERR_HTTP_REQUEST_TIMEOUT";
    const line = timedOut ? "408 Request Timeout" : "400 Bad Request";
    socket.end(`HTTP/1.1 ${line}\r\nconnection: close\r\ncontent-length: 0\r\n\r\n`);
  });
  return server;
}
