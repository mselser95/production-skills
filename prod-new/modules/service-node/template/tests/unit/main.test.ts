// verifies: implemented/composition_wiring, implemented/clean_shutdown, units_ledger/recovery_rebuild_from_log
import { spawnSync } from "node:child_process";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import { RecoveryError } from "../../src/domain/errors.ts";
import { Event } from "../../src/domain/ledger.ts";
import { Amount } from "../../src/domain/money.ts";
import { build, EXIT_CONFIG, EXIT_RECOVERY, startupExitCode } from "../../src/main.ts";
import { ConfigError, load } from "../../src/platform/config.ts";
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

  it("startupExitCode maps a start-up failure to its own code and leaves anything else alone", () => {
    expect(startupExitCode(new ConfigError("invalid configuration: SVC_PORT"))).toBe(EXIT_CONFIG);
    expect(startupExitCode(new RecoveryError("journal is corrupt: entry 0"))).toBe(EXIT_RECOVERY);
    expect(EXIT_CONFIG).not.toBe(EXIT_RECOVERY);
    expect(startupExitCode(new Error("boom"))).toBeUndefined();
    expect(startupExitCode("RecoveryError")).toBeUndefined();
    expect(startupExitCode(undefined)).toBeUndefined();
  });

  it("a bad config exits 2, a corrupt journal exits 3 and an unexpected error exits 1: distinct codes, the entry index and id on stderr, no amount, nothing listening", () => {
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
    expect(badConfig.status).toBe(2);
    expect(EXIT_CONFIG).toBe(2);
    expect(badConfig.stderr).toContain("ConfigError");
    expect(corrupt.status).toBe(3);
    expect(EXIT_RECOVERY).toBe(3);
    expect(corrupt.status).not.toBe(badConfig.status);
    expect(corrupt.stderr).toContain("RecoveryError");
    expect(corrupt.stderr).toContain("entry 0");
    expect(corrupt.stderr).not.toContain("listening");
    expect(corrupt.stdout).toBe("");
    // anything else is a bug: Node's own uncaught exit, 1, with the error on stderr
    const crash = spawnSync(
      process.execPath,
      [
        "--input-type=module",
        "-e",
        `import { main } from ${JSON.stringify(main)}; main(${JSON.stringify(env)}, { append() {}, load: () => { throw new TypeError("kaboom"); } });`,
      ],
      { encoding: "utf8", timeout: 20_000 },
    );
    expect(crash.status).toBe(1);
    expect(crash.stderr).toContain("kaboom");
    // the stderr line names the entry index and its id, never an amount
    const named = run({ ...env, SVC_PORT: "0" }, [
      { id: "evt-7", type: "refund", amount: { minor: "123456789" } },
    ]);
    expect(named.status).toBe(EXIT_RECOVERY);
    expect(named.stderr).toContain('entry 0 (id "evt-7")');
    expect(named.stderr).not.toContain("123456789");
  });
});
