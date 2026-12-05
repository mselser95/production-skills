// verifies: implemented/audit_waivers
import { describe, expect, it } from "vitest";

import { parseWaivers, toOsvConfig } from "../../gates/waivers.ts";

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
