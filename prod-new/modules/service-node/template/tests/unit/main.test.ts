// verifies: implemented/composition_wiring, implemented/clean_shutdown
import { describe, expect, it } from "vitest";

import { build } from "../../src/main.ts";
import { load } from "../../src/platform/config.ts";
import { createLogger } from "../../src/platform/logger.ts";

const env = { SVC_API_TOKEN: "m".repeat(32), SVC_REVISION: "rev-1", SVC_PORT: "0" };

describe("main", () => {
  it("build wires the service and emits build info", () => {
    const app = build(load(env), createLogger("silent"));
    expect(app.recorder.render()).toContain('svc_build_info{revision="rev-1"} 1');
    expect(app.server.listening).toBe(false);
  });

  it("a built server serves, then releases the port when closed", async () => {
    const app = build(load(env), createLogger("silent"));
    await new Promise<void>((resolve) => app.server.listen(0, "127.0.0.1", resolve));
    expect(app.server.listening).toBe(true);
    await new Promise<void>((resolve) => {
      app.server.close(() => {
        resolve();
      });
      app.server.closeAllConnections();
    });
    expect(app.server.listening).toBe(false);
  });
});
