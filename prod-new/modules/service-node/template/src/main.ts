// The composition root: the one place that wires platform, adapters and the app together.
// Run natively: `node src/main.ts` (Node 24.12+/25.2+/26 strip the types; no build step).
import type { Server } from "node:http";

import type { Logger } from "pino";

import { Api } from "./adapters/inbound/httpApi.ts";
import { createHttpServer } from "./adapters/inbound/httpServer.ts";
import { MemoryStore } from "./adapters/outbound/memoryStore.ts";
import { LedgerService } from "./app/ledgerService.ts";
import type { EventStore } from "./app/ports.ts";
import { RecoveryError } from "./domain/errors.ts";
import { SystemClock } from "./platform/clock.ts";
import { type Config, ConfigError, load } from "./platform/config.ts";
import { UuidGenerator } from "./platform/ids.ts";
import { createLogger } from "./platform/logger.ts";
import { MetricsRecorder } from "./platform/observability.ts";
import { createShutdown } from "./platform/shutdown.ts";

export interface App {
  readonly server: Server;
  readonly recorder: MetricsRecorder;
  readonly shutdown: (reason: string, code?: number) => Promise<void>;
}

/**
 * Wire the service. Nothing listens and no handler is installed: `main` does that. The ledger
 * recovers from the journal here, before any server exists: a corrupt journal throws RecoveryError.
 */
export function build(config: Config, logger: Logger, store: EventStore = new MemoryStore()): App {
  const recorder = new MetricsRecorder();
  recorder.gauge("svc_build_info", 1, { revision: config.revision });
  const service = new LedgerService(store, new SystemClock(), new UuidGenerator(), recorder);
  let ready = true;
  const api = new Api(
    service,
    () => recorder.render(),
    config.apiToken,
    () => ready,
  );
  const server = createHttpServer(api, (error) => {
    logger.error({ err: error }, "request failed");
  });
  const shutdown = createShutdown({
    server,
    setReady: (value) => {
      ready = value;
    },
    drainMs: config.shutdownDrainMs,
    timeoutMs: config.shutdownTimeoutMs,
    exit: (code) => {
      logger.flush();
      process.exit(code);
    },
    log: (message, fields) => {
      logger.info(fields ?? {}, message);
    },
  });
  return { server, recorder, shutdown };
}

/** Exit code of a refused configuration (2, as in the Python and .NET templates; 1 is left for an unexpected crash). */
export const EXIT_CONFIG = 2;
/** Exit code of a refused recovery: a corrupt journal. Distinct from EXIT_CONFIG. Codes are per template. */
export const EXIT_RECOVERY = 3;

/**
 * The exit code of a start-up failure, or undefined for any other error (which stays uncaught: Node
 * prints it and exits 1).
 */
export function startupExitCode(error: unknown): number | undefined {
  if (error instanceof ConfigError) {
    return EXIT_CONFIG;
  }
  if (error instanceof RecoveryError) {
    return EXIT_RECOVERY;
  }
  return undefined;
}

/**
 * A bad configuration or a corrupt journal ends the process before a signal handler or a listener
 * exists: one line on stderr (the error name and message; a recovery message names the entry index and
 * its id, never an amount) and the exit code startupExitCode names, so nothing is ever served.
 */
export function main(
  environ: Readonly<Record<string, string | undefined>> = process.env,
  store?: EventStore,
): void {
  let started: { config: Config; logger: Logger; app: App };
  try {
    const config = load(environ);
    const logger = createLogger(config.logLevel);
    started = { config, logger, app: build(config, logger, store) };
  } catch (error) {
    const code = startupExitCode(error);
    if (code === undefined || !(error instanceof Error)) {
      throw error;
    }
    process.stderr.write(`${error.name}: ${error.message}\n`);
    process.exitCode = code;
    return;
  }
  const { config, logger } = started;
  const { server, shutdown } = started.app;
  process.once("SIGTERM", () => void shutdown("SIGTERM"));
  process.once("SIGINT", () => void shutdown("SIGINT"));
  // Never resume after an uncaught error: log once, drain, exit non-zero.
  process.once("uncaughtException", (error) => {
    logger.fatal({ err: error }, "uncaught exception");
    void shutdown("uncaughtException", 1);
  });
  process.once("unhandledRejection", (reason) => {
    logger.fatal({ err: reason }, "unhandled rejection");
    void shutdown("unhandledRejection", 1);
  });
  server.listen(config.port, config.host, () => {
    const address = server.address();
    const port = typeof address === "object" && address !== null ? address.port : config.port;
    logger.info({ host: config.host, port, revision: config.revision }, "listening");
  });
}

if (import.meta.main) {
  main();
}
