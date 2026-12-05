// verifies: implemented/graceful_drain
import { describe, expect, it } from "vitest";

import { createShutdown } from "../../src/platform/shutdown.ts";

function harness(closeDelayMs: number, timeoutMs: number) {
  const events: string[] = [];
  const server = {
    close(cb: (error?: Error) => void) {
      events.push("close");
      setTimeout(() => {
        cb();
      }, closeDelayMs);
    },
    closeAllConnections() {
      events.push("cut");
    },
  };
  const done = new Promise<number>((resolve) => {
    const shutdown = createShutdown({
      server,
      setReady: (r) => {
        events.push(`ready=${String(r)}`);
      },
      drainMs: 5,
      timeoutMs,
      onClosed: () => {
        events.push("pools");
      },
      exit: resolve,
      log: () => undefined,
    });
    void shutdown("test");
    void shutdown("second signal");
  });
  return { events, done };
}

describe("shutdown", () => {
  it("flips readiness first, closes once, closes pools after the server, exits 0", async () => {
    const { events, done } = harness(10, 500);
    expect(await done).toBe(0);
    expect(events).toEqual(["ready=false", "close", "pools"]);
  });

  it("cuts connections after close() when the deadline passes and exits non-zero", async () => {
    const { events, done } = harness(400, 30);
    expect(await done).toBe(1);
    expect(events).toEqual(["ready=false", "close", "cut", "pools"]);
  });
});
