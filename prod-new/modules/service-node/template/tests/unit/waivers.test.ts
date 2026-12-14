// verifies: implemented/audit_waivers
import { describe, expect, it } from "vitest";

import { spawnSync } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { parseWaivers, resolveNow, toOsvConfig } from "../../gates/waivers.ts";

const today = new Date("2026-12-04T10:00:00Z");
const good = "GHSA-aaaa-bbbb-cccc 2027-01-15 platform-team transitive, no fix released";

describe("audit waivers", () => {
  it("accepts a well-formed waiver (the control) and an empty file", () => {
    const parsed = parseWaivers(`# comment\n\n${good}\n`, today);
    expect(parsed.problems).toEqual([]);
    expect(parsed.waivers).toHaveLength(1);
    expect(parseWaivers("# only comments\n", today)).toEqual({ waivers: [], problems: [] });
  });

  it("is honoured through the expiry date and refused the day after", () => {
    expect(parseWaivers("CVE-2026-1 2026-12-04 bob why", today).problems).toEqual([]);
    expect(parseWaivers("CVE-2026-1 2026-12-03 bob why", today).problems[0]).toMatch(/expired/);
  });

  it.each([
    ["no owner and reason", "CVE-2026-1 2027-01-01"],
    ["no reason", "CVE-2026-1 2027-01-01 bob"],
    ["bad id", "nope 2027-01-01 bob why"],
    ["impossible date", "CVE-2026-1 2027-02-31 bob why"],
    ["date not ISO", "CVE-2026-1 01/02/2027 bob why"],
    ["owner with caps", "CVE-2026-1 2027-01-01 Bob why"],
    ["expiry too far ahead", "CVE-2026-1 2028-01-01 bob why"],
  ])("refuses %s", (_name, line) => {
    expect(parseWaivers(line, today).problems).not.toEqual([]);
  });

  it("refuses a duplicate id", () => {
    const text = `${good}\n${good}`;
    expect(parseWaivers(text, today).problems.join()).toMatch(/duplicate/);
  });

  it("renders an osv-scanner ignore entry carrying the expiry", () => {
    const toml = toOsvConfig(parseWaivers(good, today).waivers);
    expect(toml).toContain('id = "GHSA-aaaa-bbbb-cccc"');
    expect(toml).toContain("ignoreUntil = 2027-01-15");
  });
});

// verifies: implemented/audit_waivers
// provenance: candidate (ttl 2027-06-30) -- the forward-clock hypothesis: a waiver written today must still be judged by the clock
describe("audit waivers under a forward clock (FAKE_NOW)", () => {
  const gate = join(import.meta.dirname, "../../gates/waivers.ts");
  const run = (fakeNow: string | undefined, line: string) => {
    const dir = mkdtempSync(join(tmpdir(), "waivers-fc-"));
    try {
      const file = join(dir, "w.txt");
      writeFileSync(file, `${line}\n`);
      const env: Record<string, string> = { ...(process.env as Record<string, string>) };
      delete env.FAKE_NOW;
      if (fakeNow !== undefined) env.FAKE_NOW = fakeNow;
      return spawnSync("node", [gate, file], { env, encoding: "utf8" });
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  };
  const inDays = (n: number) => new Date(Date.now() + n * 86_400_000).toISOString().slice(0, 10);
  const line = () => `GHSA-aaaa-bbbb-cccc ${inDays(30)} platform-team transitive, no fix released`;

  it("accepts a waiver expiring in 30 days on the real clock (the control)", () => {
    expect(run(undefined, line()).status).toBe(0);
  });

  it("refuses the same waiver once the injected clock is 365 days ahead (it has expired)", () => {
    const r = run(new Date(Date.now() + 365 * 86_400_000).toISOString(), line());
    expect(r.status).toBe(1);
    expect(r.stderr).toMatch(/expir|past/i);
  });

  it("refuses a FAKE_NOW before the real clock, so the env cannot revive an expired waiver", () => {
    expect(() => resolveNow({ FAKE_NOW: "2020-01-01T00:00:00Z" })).toThrow(/forward/);
    expect(() => resolveNow({ FAKE_NOW: "garbage" })).toThrow(/not a date/);
    expect(resolveNow({}).getTime()).toBeGreaterThan(0);
  });
});
