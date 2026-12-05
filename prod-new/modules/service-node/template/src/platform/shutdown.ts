// Graceful shutdown: flip readiness, wait for the load balancer, stop accepting, drain in-flight
// requests up to a deadline, then cut what is left. Idempotent: a second signal does nothing.
export interface Closable {
  close(callback: (error?: Error) => void): unknown;
  closeAllConnections(): void;
}

export interface ShutdownOptions {
  readonly server: Closable;
  readonly setReady: (ready: boolean) => void;
  readonly drainMs: number;
  readonly timeoutMs: number;
  /** Close outbound adapters (pools) after the server; runs before the exit. */
  readonly onClosed?: () => Promise<void> | void;
  readonly exit: (code: number) => void;
  readonly log: (message: string, fields?: Record<string, unknown>) => void;
}

const sleep = (ms: number): Promise<void> =>
  new Promise((resolve) => {
    setTimeout(resolve, ms);
  });

export function createShutdown(
  options: ShutdownOptions,
): (reason: string, code?: number) => Promise<void> {
  let started: Promise<void> | undefined;

  async function run(reason: string, code: number): Promise<void> {
    options.log("shutdown started", { reason });
    options.setReady(false); // /readyz answers 503 before the listener closes
    if (options.drainMs > 0) {
      await sleep(options.drainMs);
    }
    const closed = new Promise<boolean>((resolve) => {
      options.server.close((error) => {
        resolve(error === undefined);
      });
    });
    const deadline = sleep(options.timeoutMs).then(() => false);
    const drained = await Promise.race([closed.then(() => true), deadline]);
    let exitCode = code;
    if (!drained) {
      options.log("shutdown deadline reached, cutting connections");
      options.server.closeAllConnections(); // AFTER close(): the order the Node docs require
      exitCode = 1;
    }
    await options.onClosed?.();
    options.exit(exitCode);
  }

  return (reason, code = 0) => {
    started ??= run(reason, code);
    return started;
  };
}
