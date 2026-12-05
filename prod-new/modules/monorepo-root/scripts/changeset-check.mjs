// changeset-check.mjs -- the changeset gate, node standard library only (no @changesets/cli).
// Usage: node scripts/changeset-check.mjs [--root DIR] [--base REF | --changed FILE]
//   --base REF     changed files = `git diff --name-only --no-renames REF...HEAD` (REF is validated, git runs as argv, no shell)
//                  (when --base is absent the CHANGESET_BASE environment variable is read the same way: `make` passes BASE that way)
//   --changed FILE changed files = the lines of FILE (tests, no git needed)
//   neither        only the changesets themselves are validated
// Exit 0 ok, 1 findings, 2 cannot run.
import { execFileSync } from "node:child_process";
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";

const argv = process.argv.slice(2);
const opt = (name) => {
  const i = argv.indexOf(name);
  return i === -1 ? undefined : argv[i + 1];
};
const root = opt("--root") ?? ".";
const base = opt("--base") ?? process.env.CHANGESET_BASE; // set but empty is an error below, never "ok"
const changedFile = opt("--changed");
const BUMPS = new Set(["patch", "minor", "major"]);

const die = (msg) => {
  console.error(`changeset-check: ${msg}`);
  process.exit(2);
};

// the ref is data for git, never an option or a shell word: ref-safe characters only, no leading `-`, no `..`, no `@{`
if (base !== undefined && (base === "" || !/^[A-Za-z0-9_][A-Za-z0-9._\/@^~-]*$/.test(base) || base.includes("..") || base.includes("@{"))) {
  die(`refusing --base ${JSON.stringify(base)}: not a plain git ref (letters, digits and . _ / @ ^ ~ - only, no leading -, no ..)`);
}

// a path under a package ships unless it is documentation or a test (explicit; README.md documents this list)
const NOT_SHIPPED = [/\.md$/i, /^(docs?|tests?|__tests__)\//, /\.(test|spec)\.[A-Za-z0-9]+$/];
const ships = (rel) => !NOT_SHIPPED.some((re) => re.test(rel));

// workspace package globs: the `packages:` list of pnpm-workspace.yaml, only `dir/*` or `dir` forms
const wsPath = join(root, "pnpm-workspace.yaml");
if (!existsSync(wsPath)) die("no pnpm-workspace.yaml in " + root);
const globs = [];
let inPackages = false;
for (const line of readFileSync(wsPath, "utf8").split("\n")) {
  if (/^packages:\s*$/.test(line)) inPackages = true;
  else if (/^\S/.test(line)) inPackages = false;
  else if (inPackages) {
    const m = line.match(/^\s+-\s+["']?([^"'\s#]+)["']?/);
    if (m) globs.push(m[1]);
  }
}
const dirsOf = (g) => {
  if (g.endsWith("/*")) {
    const parent = g.slice(0, -2);
    const abs = join(root, parent);
    if (!existsSync(abs)) return [];
    return readdirSync(abs, { withFileTypes: true })
      .filter((d) => d.isDirectory())
      .map((d) => `${parent}/${d.name}`);
  }
  return [g];
};
const pkgs = new Map(); // name -> dir
const isPrivate = new Set(); // `"private": true` packages are never published: no changeset is required for them
for (const g of globs) {
  for (const dir of dirsOf(g)) {
    const pj = join(root, dir, "package.json");
    if (!existsSync(pj)) continue;
    const j = JSON.parse(readFileSync(pj, "utf8"));
    if (typeof j.name === "string") {
      pkgs.set(j.name, dir);
      if (j.private === true) isPrivate.add(j.name);
    }
  }
}

let ignore = [];
const cfgPath = join(root, ".changeset", "config.json");
if (existsSync(cfgPath)) ignore = JSON.parse(readFileSync(cfgPath, "utf8")).ignore ?? [];

const findings = [];
const covered = new Set();
const csDir = join(root, ".changeset");
const files = existsSync(csDir)
  ? readdirSync(csDir).filter((f) => f.endsWith(".md") && f !== "README.md").sort()
  : [];
for (const f of files) {
  const lines = readFileSync(join(csDir, f), "utf8").replace(/\r\n/g, "\n").split("\n");
  const where = `.changeset/${f}`;
  if (lines[0] !== "---") {
    findings.push(`${where}: malformed frontmatter (first line is not ---)`);
    continue;
  }
  const close = lines.indexOf("---", 1);
  if (close === -1) {
    findings.push(`${where}: malformed frontmatter (no closing ---)`);
    continue;
  }
  const seen = new Set();
  for (const line of lines.slice(1, close)) {
    if (line.trim() === "") continue;
    const m = line.match(/^\s*(?:"([^"]+)"|'([^']+)'|([^\s:"']+))\s*:\s*(\S+)\s*$/);
    if (!m) {
      findings.push(`${where}: malformed frontmatter line ${JSON.stringify(line)}`);
      continue;
    }
    const name = m[1] ?? m[2] ?? m[3];
    const bump = m[4].replace(/^["']|["']$/g, "");
    if (seen.has(name)) findings.push(`${where}: package ${name} listed twice`);
    seen.add(name);
    if (!pkgs.has(name)) findings.push(`${where}: unknown package ${name}`);
    if (!BUMPS.has(bump)) findings.push(`${where}: invalid bump ${JSON.stringify(bump)} for ${name} (patch|minor|major)`);
    covered.add(name);
  }
  if (lines.slice(close + 1).join("\n").trim() === "") findings.push(`${where}: empty summary`);
}

let changed;
if (changedFile !== undefined) {
  changed = readFileSync(changedFile, "utf8").split("\n").filter(Boolean);
} else if (base !== undefined) {
  try {
    changed = execFileSync("git", ["-C", root, "diff", "--name-only", "--no-renames", "--end-of-options", `${base}...HEAD`], { encoding: "utf8" })
      .split("\n")
      .filter(Boolean);
  } catch (e) {
    die(`git diff against ${base} failed: ${e.message}`);
  }
}
if (changed !== undefined) {
  for (const [name, dir] of [...pkgs].sort()) {
    if (ignore.includes(name) || isPrivate.has(name) || covered.has(name)) continue;
    const hit = changed.find((p) => p.startsWith(`${dir}/`) && ships(p.slice(dir.length + 1)));
    if (hit) findings.push(`package ${name}: ${hit} changed and no changeset names it`);
  }
}

if (findings.length > 0) {
  for (const f of findings) console.error(`FAIL ${f}`);
  console.error(`changeset-check: ${findings.length} finding(s)`);
  process.exit(1);
}
console.log(`changeset-check: ok (${files.length} changeset(s), ${pkgs.size} package(s))`);
