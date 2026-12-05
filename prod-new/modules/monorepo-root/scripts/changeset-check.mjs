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
for (let i = 0; i < argv.length; i++) {
  if (["--root", "--base", "--changed"].includes(argv[i])) i++; // a flag and its value
  else {
    console.error(`changeset-check: unknown argument ${JSON.stringify(argv[i])} (usage: [--root DIR] [--base REF | --changed FILE])`);
    process.exit(2);
  }
}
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
const early = []; // findings found while discovering packages
for (const g of globs) {
  for (const dir of dirsOf(g)) {
    const pj = join(root, dir, "package.json");
    if (!existsSync(pj)) continue;
    const j = JSON.parse(readFileSync(pj, "utf8"));
    if (typeof j.name !== "string" || j.name === "") early.push(`${dir}/package.json: no "name" (a workspace package must be named)`);
    else if (pkgs.has(j.name)) early.push(`package name ${j.name} is used twice (${pkgs.get(j.name)} and ${dir})`);
    else pkgs.set(j.name, dir);
  }
}
if (pkgs.size === 0) early.push(`0 packages is not a check: pnpm-workspace.yaml globs ${JSON.stringify(globs)} matched no package.json (only "dir/*" and "dir" forms are expanded)`);

let ignore = [];
const cfgPath = join(root, ".changeset", "config.json");
if (existsSync(cfgPath)) ignore = JSON.parse(readFileSync(cfgPath, "utf8")).ignore ?? [];
if (!Array.isArray(ignore) || !ignore.every((e) => typeof e === "string")) die(".changeset/config.json: ignore must be an array of strings");
// `ignore` (the @changesets/cli key) is the ONLY opt-out: a `"private": true` package is checked like any other
// (the key `privatePackages` of @changesets/cli governs versioning and tagging of private packages, not this gate)

const findings = [...early];
// an `ignore` entry is a package name or a glob (`*` matches any run of characters, as @changesets/cli accepts); one that matches nothing is stale
const globRe = (g) => new RegExp("^" + g.split("*").map((x) => x.replace(/[.+?^${}()|[\]\\]/g, "\\$&")).join(".*") + "$");
const skipped = new Map(); // package name -> the ignore entry that skips it
for (const entry of ignore) {
  const re = globRe(entry);
  const hits = [...pkgs.keys()].filter((n) => re.test(n));
  if (hits.length === 0) findings.push(`.changeset/config.json: ignore lists ${entry}, which matches no workspace package (stale opt-out)`);
  for (const n of hits) if (!skipped.has(n)) skipped.set(n, entry);
}
if (pkgs.size > 0 && pkgs.size - skipped.size === 0) findings.push(`0 packages is not a check: the ignore list skips all ${pkgs.size} workspace package(s), none is left to check`);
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
    if (skipped.has(name) || covered.has(name)) continue;
    const hit = changed.find((p) => p.startsWith(`${dir}/`) && ships(p.slice(dir.length + 1)));
    if (hit) findings.push(`package ${name}: ${hit} changed and no changeset names it`);
  }
}

for (const [name, entry] of skipped) console.log(`changeset-check: skipped ${name}: matched by .changeset/config.json ignore entry ${entry} (explicit opt-out)`);
if (findings.length > 0) {
  for (const f of findings) console.error(`FAIL ${f}`);
  console.error(`changeset-check: ${findings.length} finding(s)`);
  process.exit(1);
}
console.log(`changeset-check: ok (${files.length} changeset(s), ${pkgs.size} package(s))`);
