// verifies: implemented/gates_exist, implemented/provenance_headers
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

const root = join(import.meta.dirname, "..", "..");
const production = readFileSync(join(root, "production.yaml"), "utf8");
const read = (name: string): string => readFileSync(join(root, name), "utf8");
const testFiles = readdirSync(join(root, "tests"), { recursive: true, encoding: "utf8" }).filter(
  (p) => p.endsWith(".test.ts"),
);
const lines = (text: string, from: string, to: string): string[] =>
  text.slice(text.indexOf(from), text.indexOf(to)).split("\n");
const ID = /^\s+([a-z_]+): (tests\/\S+\.test\.ts)::(.+)$/;

function declared(): Map<string, { file: string; title: string }> {
  const out = new Map<string, { file: string; title: string }>();
  for (const [section, from, to] of [
    ["units_ledger", "capabilities:", "\nimplemented:"],
    ["implemented", "\nimplemented:", "\ndriven:"],
  ] as const) {
    for (const line of lines(production, from, to)) {
      const m = ID.exec(line);
      if (m?.[1] !== undefined && m[2] !== undefined && m[3] !== undefined) {
        out.set(`${section}/${m[1]}`, { file: m[2], title: m[3] });
      }
    }
  }
  return out;
}

describe("provenance", () => {
  it("every declared test id names a file and a title that exist, and the file cites the clause", () => {
    const ids = declared();
    expect(ids.size).toBeGreaterThan(20);
    for (const [clause, { file, title }] of ids) {
      expect(existsSync(join(root, file)), `${clause}: ${file}`).toBe(true);
      expect(read(file), `${clause}: ${title}`).toContain(title);
      expect(read(file).split("\n")[0], `${file} must cite ${clause}`).toContain(clause);
    }
  });

  it("every cited clause is declared in production.yaml", () => {
    const ids = declared();
    for (const file of testFiles) {
      const header = read(join("tests", file)).split("\n")[0] ?? "";
      expect(header, file).toMatch(/^\/\/ verifies: /);
      for (const clause of header.match(/\b(?:units_ledger|implemented)\/[a-z_]+/g) ?? []) {
        expect(ids.has(clause), `${file} cites undeclared ${clause}`).toBe(true);
      }
    }
  });

  it("every gate production.yaml names is a real make target with a recipe", () => {
    const gates = [...production.matchAll(/^\s+(cheap|presubmit): "make ([a-z-]+)"$/gm)];
    expect(gates.map((g) => g[1]).sort()).toEqual(["cheap", "presubmit"]);
    const make = `${read("Makefile")}\n${read("unit.mk")}`;
    for (const [, kind, target] of gates) {
      const at = make.search(new RegExp(`^${target ?? ""}:`, "m"));
      expect(at, `${kind ?? ""}: make ${target ?? ""}`).toBeGreaterThanOrEqual(0);
      expect(make.slice(at).split("\n")[1] ?? "", `${target ?? ""} has a recipe`).toMatch(/^\t\S/);
    }
  });
});
