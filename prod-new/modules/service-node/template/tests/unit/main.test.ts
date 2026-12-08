// verifies: implemented/composition_wiring, implemented/clean_shutdown, units_ledger/recovery_rebuild_from_log
import { spawnSync } from "node:child_process";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import { RecoveryError } from "../../src/domain/errors.ts";
import { Event } from "../../src/domain/ledger.ts";
import { Amount } from "../../src/domain/money.ts";
import { build } from "../../src/main.ts";
import { load } from "../../src/platform/config.ts";
import { createLogger } from "../../src/platform/logger.ts";
import { ListStore } from "../support/fakes.ts";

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

  const dup = [
    new Event("a", "deposited", new Amount(5n)),
    new Event("a", "deposited", new Amount(3131n)),
  ];

  it("build refuses a corrupt journal before any server exists", () => {
    expect(() => build(load(env), createLogger("silent"), new ListStore(dup))).toThrow(
      RecoveryError,
    );
  });

  it("a corrupt journal ends the process like a bad config: exit 1, message on stderr, nothing listening", () => {
    const main = join(import.meta.dirname, "..", "..", "src", "main.ts");
    const run = (environ: Record<string, string>, entries: unknown) =>
      spawnSync(
        process.execPath,
        [
          "--input-type=module",
          "-e",
          `import { main } from ${JSON.stringify(main)}; main(${JSON.stringify(environ)}, { append() {}, load: () => ${JSON.stringify(entries)} });`,
        ],
        { encoding: "utf8", timeout: 20_000 },
      );
    // JSON entries are plain objects: well-formed ones are refused as "malformed" (not Event instances),
    // which is the point: nothing serves from a journal it cannot vouch for.
    const corrupt = run({ ...env, SVC_PORT: "0" }, [null]);
    const badConfig = run({ SVC_PORT: "0" }, []);
    expect(badConfig.status).toBe(1);
    expect(corrupt.status).toBe(badConfig.status);
    expect(corrupt.stderr).toContain("RecoveryError");
    expect(corrupt.stderr).toContain("entry 0");
    expect(corrupt.stderr).not.toContain("listening");
    expect(corrupt.stdout).toBe("");
  });
});
