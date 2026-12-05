// verifies: implemented/refuses_bad_config
import { describe, expect, it } from "vitest";

import { ConfigError, load } from "../../src/platform/config.ts";

const token = "k".repeat(32);

describe("config", () => {
  it("applies defaults and freezes the result", () => {
    const config = load({ SVC_API_TOKEN: token });
    expect(config).toMatchObject({ host: "127.0.0.1", port: 8080, shutdownTimeoutMs: 10_000 });
    expect(Object.isFrozen(config)).toBe(true);
  });

  it.each([
    {},
    { SVC_API_TOKEN: "short" },
    { SVC_API_TOKEN: `${token} ` },
    { SVC_API_TOKEN: token, SVC_PORT: "70000" },
    { SVC_API_TOKEN: token, SVC_PORT: "1e3" },
  ])("refuses %j", (env) => {
    expect(() => load(env)).toThrow(ConfigError);
  });

  it("the error names the variable and never the rejected value", () => {
    expect(() => load({ SVC_API_TOKEN: "secret-value" })).toThrow(/SVC_API_TOKEN/);
    expect(() => load({ SVC_API_TOKEN: "secret-value" })).not.toThrow(/secret-value/);
  });
});
