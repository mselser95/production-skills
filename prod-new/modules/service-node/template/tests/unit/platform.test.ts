// verifies: implemented/platform_config, implemented/platform_clock_ids
import { describe, expect, it } from "vitest";

import { SystemClock } from "../../src/platform/clock.ts";
import { load } from "../../src/platform/config.ts";
import { UuidGenerator } from "../../src/platform/ids.ts";

describe("platform", () => {
  it("config defaults and overrides", () => {
    const base = { SVC_API_TOKEN: "p".repeat(32) };
    expect(load(base)).toMatchObject({
      host: "127.0.0.1",
      port: 8080,
      logLevel: "info",
      revision: "unknown",
    });
    const set = load({
      ...base,
      SVC_PORT: "9000",
      SVC_HOST: "0.0.0.0",
      SVC_LOG_LEVEL: "warn",
      SHUTDOWN_DRAIN_MS: "50",
    });
    expect(set).toMatchObject({
      port: 9000,
      host: "0.0.0.0",
      logLevel: "warn",
      shutdownDrainMs: 50,
    });
  });

  it("clocks and id generators", () => {
    const before = Date.now();
    const now = new SystemClock().now().getTime();
    expect(now).toBeGreaterThanOrEqual(before);
    const ids = new UuidGenerator();
    expect(new Set([ids.newId(), ids.newId(), ids.newId()]).size).toBe(3);
    expect(ids.newId()).toMatch(/^[0-9a-f-]{36}$/);
  });
});
