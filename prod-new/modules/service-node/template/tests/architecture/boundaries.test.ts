// verifies: implemented/zones_enforced, implemented/domain_is_pure, implemented/no_float_money, implemented/config_in_one_place, implemented/strip_compatible_syntax
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { join, relative } from "node:path";
import { describe, expect, it } from "vitest";

import { sourceFiles } from "../support/emissions.ts";

const root = join(import.meta.dirname, "..", "..");
const files = sourceFiles(join(root, "src")).map((path) => ({
  rel: relative(root, path),
  text: readFileSync(path, "utf8"),
}));
const under = (prefix: string) => files.filter((f) => f.rel.startsWith(prefix));

describe("architecture", () => {
  it("dependency-cruiser finds no violation in src/", () => {
    const run = () =>
      execFileSync(
        join(root, "node_modules/.bin/depcruise"),
        ["src", "--config", ".dependency-cruiser.cjs"],
        { cwd: root, stdio: "pipe", encoding: "utf8" },
      );
    expect(run).not.toThrow();
  });

  it("only platform/config.ts reads the process environment", () => {
    const readers = files.filter((f) => /process\.env\b/.test(f.text)).map((f) => f.rel);
    expect(readers.sort()).toEqual(["src/main.ts", "src/platform/config.ts"]);
    // main.ts only passes it on as a default argument, it never indexes it
    expect(files.find((f) => f.rel === "src/main.ts")?.text).not.toMatch(/process\.env\./);
  });

  it("the domain and app are pure: no clock, no randomness, no node: import", () => {
    for (const f of [...under("src/domain/"), ...under("src/app/")]) {
      expect(f.text, f.rel).not.toMatch(/Math\.random|Date\.now|new Date\(|node:/);
    }
  });

  it("no float in the domain or app", () => {
    for (const f of [...under("src/domain/"), ...under("src/app/")]) {
      expect(f.text, f.rel).not.toMatch(
        /parseFloat|Number\(|\bnumber\b[^;\n]*(amount|balance|minor)|Math\.(round|floor|ceil|trunc)/i,
      );
    }
  });

  it("no TypeScript syntax that Node type stripping rejects", () => {
    for (const f of files) {
      expect(f.text, f.rel).not.toMatch(/^\s*(export\s+)?(const\s+)?enum\s/m);
      expect(f.text, f.rel).not.toMatch(/^\s*(export\s+)?namespace\s/m);
      expect(f.text, f.rel).not.toMatch(
        /constructor\([^)]*\b(private|public|protected|readonly)\s/,
      );
    }
  });

  it("relative imports carry the .ts extension", () => {
    for (const f of files) {
      for (const m of f.text.matchAll(/from "(\.[^"]*)"/g)) {
        expect(m[1], f.rel).toMatch(/\.ts$/);
      }
    }
  });

  it("production source cannot reach the lenient replay: no tests/ import, no replay export", () => {
    for (const f of files) {
      expect(f.text, f.rel).not.toMatch(/from "[^"]*\/tests\/|export (async )?function replay\b/);
    }
    expect(
      files.some((f) => f.text.includes("tests/support")),
      "no src file names tests/support",
    ).toBe(false);
  });

  it("the format gate covers the whole tree: `prettier --check .`, ignoring only generated files and the two text-parsed alert files", () => {
    expect(readFileSync(join(root, "package.json"), "utf8")).toContain(
      '"format:check": "prettier --check ."',
    );
    const ignored = readFileSync(join(root, ".prettierignore"), "utf8")
      .split("\n")
      .filter((l) => l.trim() !== "" && !l.startsWith("#"));
    expect(ignored.sort()).toEqual([
      "coverage",
      "node_modules",
      "observability/alerts/node.rules.test.yml",
      "observability/alerts/node.rules.yml",
      "pnpm-lock.yaml",
    ]);
  });
});
