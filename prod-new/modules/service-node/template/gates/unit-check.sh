#!/usr/bin/env bash
# service-node-check.sh [unit-dir]: hermetic static check of the Node service template (no docker, no
# network, seconds). Default dir: the module's template/. Prints `FAIL <rule>: <why>` per violation and
# `service-node-check: ok|FAIL n`. Rules: exact pins, digest-pinned images, install policy, strict
# tsconfig, lint preset, non-root image, no secrets in tree, env read in one place, manifest names, alert rules,
# no scheduled workflow (workflow-schedule).
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [ -n "${1:-}" ]; then d="$1"; elif [ -d "$here/template" ]; then d="$here/template"; else d="$here"; fi
fails=0
fail() { echo "FAIL $1: $2"; fails=$((fails + 1)); }
# one <file> <ERE>: the key appears exactly once in the file (a later duplicate would override) and matches.
one() { [ "$(grep -cE "^${2%%:*}:" "$1")" = 1 ] && grep -Eq "$2" "$1"; }
need() { [ -f "$d/$1" ] || { fail files "missing $1"; return 1; }; }

# pins: every dependency version is exact (digits.digits.digits or an npm: alias to one)
if need package.json; then
  bad="$(awk '/"(dependencies|devDependencies)"/{on=1;next} on&&/^  }/{on=0} on&&/^ +"[^"]+": "/' "$d/package.json" \
    | grep -vE '": "(npm:[^"@]+@)?[0-9]+\.[0-9]+\.[0-9]+"' || true)"
  ndeps="$(awk '/"(dependencies|devDependencies)"/{on=1;next} on&&/^  }/{on=0} on&&/^ +"[^"]+": "/' "$d/package.json" | wc -l | tr -d ' ')"
  [ "$ndeps" -ge 10 ] || fail exact-pins "only $ndeps dependencies found (an empty or unparsed list proves nothing)"
  # the manifest is PARSED (a grep for "overrides" missed `"pnpm" : {...}` and `"resolutions"` spellings): exact top-level
  # key allowlist (pnpm, overrides, resolutions, bundled dependencies and every other field are refused), no install-time hook
  # script, every dependency an exact version or an npm: alias to one; duplicate keys are refused by the check below
  pkgbad="$(python3 -I -B - "$d/package.json" <<'PYPKG'
import json, re, sys
KEYS = {"name", "version", "private", "type", "packageManager", "engines", "imports", "scripts", "dependencies", "devDependencies"}
HOOK = re.compile(r"(?:pre|post)?(?:install|uninstall|prepare|pack|publish)|prepublishOnly|prepublish|pnpm:.*")
ALIAS = {"typescript-native": "typescript"}
DEP = re.compile(r"(?:npm:(?:@[a-z0-9][a-z0-9._-]*/)?[a-z0-9][a-z0-9._-]*@)?\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?")
def h(p):
    k = [a for a, _ in p]
    if len(k) != len(set(k)):
        raise ValueError("duplicate key")
    return dict(p)
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"), object_pairs_hook=h)
except ValueError as e:
    print("unparseable: %s" % e); sys.exit(0)
bad = []
if not isinstance(d, dict):
    bad.append("not an object")
else:
    bad += ["key %s is outside the allowlist" % k for k in d if k not in KEYS]
    sc = d.get("scripts", {})
    bad += ["install hook script %s" % k for k in (sc if isinstance(sc, dict) else {}) if HOOK.fullmatch(k)]
    for fld in ("dependencies", "devDependencies"):
        deps = d.get(fld, {})
        if not isinstance(deps, dict):
            bad.append("%s is not an object" % fld); continue
        bad += ["%s %s is not an exact version" % (fld, n) for n, v in deps.items() if not isinstance(v, str) or not DEP.fullmatch(v)]
        bad += ["%s %s aliases a different package" % (fld, n) for n, v in deps.items()
                if isinstance(v, str) and v.startswith("npm:") and v[4:].rsplit("@", 1)[0] not in (n, ALIAS.get(n))]
print("; ".join(bad))
PYPKG
)" || pkgbad="the package.json parse did not run"
  [ -z "$pkgbad" ] || fail exact-pins "package.json: $pkgbad"
  [ -z "$bad" ] || fail exact-pins "non-exact version: $(echo "$bad" | tr -s ' \n' ' ')"
  python3 -c 'import json,sys
def h(p):
    k=[a for a,_ in p]
    if len(k)!=len(set(k)): raise ValueError("duplicate key")
    return dict(p)
json.load(open(sys.argv[1]),object_pairs_hook=h)' "$d/package.json" 2>/dev/null || fail json-duplicate-keys "package.json is invalid JSON or has a duplicate key (pnpm takes the last)"
  pmline="$(grep -E '^ *"packageManager":' "$d/package.json" || true)"
  grep -Eq '^ *"packageManager": "pnpm@[0-9]+\.[0-9]+\.[0-9]+(\+sha512\.[0-9a-f]+)?",?$' <<<"$pmline" && [ "$(grep -c . <<<"$pmline")" = 1 ] \
    || fail pnpm-pin "packageManager is not exactly pnpm@MAJOR.MINOR.PATCH[+sha512.hex] (it is pasted nowhere, but a payload here is refused early)"
  grep -q '"engines"' "$d/package.json" || fail engines "no engines range"
  grep -q '"type": "module"' "$d/package.json" || fail esm "package.json is not type module"
fi
if need .nvmrc; then [ "$(tr -d '[:space:]' <"$d/.nvmrc")" = 26 ] || fail node-version ".nvmrc is not 26"; fi

# images by digest
if need image.lock; then
  for k in NODE_IMAGE OSV_IMAGE; do
    [ "$(grep -c "^$k=" "$d/image.lock")" = 1 ] && grep -Eq "^$k=[a-z0-9][a-z0-9./_:-]*@sha256:[0-9a-f]{64}\$" "$d/image.lock" || fail image-digest "$k is not pinned by sha256 digest"
  done
fi

# install policy
if need pnpm-workspace.yaml; then
  w="$d/pnpm-workspace.yaml"
  one "$w" '^minimumReleaseAge: 10080$' || fail release-age "minimumReleaseAge is not 10080 (7 days)"
  one "$w" '^strictPeerDependencies: true$' || fail strict-peers "strictPeerDependencies is not true"
  one "$w" '^trustPolicy: no-downgrade$' || fail trust-policy "trustPolicy is not no-downgrade"
  one "$w" '^onlyBuiltDependencies: \[\]$' || fail install-scripts "onlyBuiltDependencies is not empty"
  one "$w" '^blockExoticSubdeps: true$' || fail exotic-subdeps "blockExoticSubdeps is not true"
fi
if [ -f "$d/pnpm-workspace.yaml" ]; then
  # a STRICT flat parse (stdlib only): every line is a comment, blank, or `key: value` with a bare key; quoted keys,
  # indentation, flow maps, anchors, duplicate keys and any key outside the allowlist are refused (a grep for ^[A-Za-z] let
  # `"overrides": {...}` and `"packages": [...]` through)
  wsbad="$(python3 -I -B - "$d/pnpm-workspace.yaml" <<'PYWS'
import re, sys
ALLOW = {"engineStrict": "true", "strictPeerDependencies": "true", "strictDepBuilds": "true", "blockExoticSubdeps": "true",
         "trustPolicy": "no-downgrade", "onlyBuiltDependencies": "[]", "minimumReleaseAge": None}
seen, bad = set(), []
for n, line in enumerate(open(sys.argv[1], encoding="utf-8").read().split("\n"), 1):
    if line.strip() == "" or line.startswith("#"):
        continue
    m = re.fullmatch(r"([A-Za-z][A-Za-z0-9]*): (\S+)", line)
    if not m:
        bad.append("line %d is not a bare `key: value`" % n); continue
    k, v = m.groups()
    if k not in ALLOW:
        bad.append("key %s is outside the allowlist" % k); continue
    if k in seen:
        bad.append("duplicate key %s" % k)
    seen.add(k)
    if k == "minimumReleaseAge":
        if not re.fullmatch(r"[0-9]+", v) or int(v) < 10080:
            bad.append("minimumReleaseAge is below 10080")
    elif v != ALLOW[k]:
        bad.append("%s is not %s" % (k, ALLOW[k]))
print("; ".join(bad))
PYWS
)" || wsbad="the workspace parse did not run"
  [ -z "$wsbad" ] || fail workspace-keys "pnpm-workspace.yaml: $wsbad"
  one "$d/pnpm-workspace.yaml" '^strictDepBuilds: true$' || fail strict-builds "strictDepBuilds is not true (once)"
fi
if need pnpm-lock.yaml >/dev/null; then
  # STDLIB-only strict read of the lockfile (no YAML library here): only the five pnpm sections at column 0; every package
  # entry has exactly one `resolution: {integrity: sha512-...}` line and nothing else; no URL / git / file / link / workspace
  # source on any line. What this cannot parse it refuses.
  lockbad="$(python3 -I -B - "$d/pnpm-lock.yaml" "$d/package.json" <<'PYLOCK'
import json, re, sys
TOP = {"lockfileVersion", "settings", "importers", "packages", "snapshots"}
ENTRY = re.compile(r"  '?(?:@[a-z0-9._-]+/)?[a-z0-9._-]+@\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?'?:")
RES = re.compile(r"    resolution: \{integrity: sha512-[A-Za-z0-9+/]+={0,2}\}")
SRC = re.compile(r"://|git\+|(?:^|[\s:'\"(])(?:link|file|github|git):")
def unq(s):
    s = s.strip()
    return s[1:-1] if len(s) >= 2 and s[0] == s[-1] and s[0] in "'\"" else s
def base(v):
    return v.split("(", 1)[0]
bad, seen, sec, entries, res = [], set(), None, 0, 0
imp, snap, pkgkeys = {}, {}, set()
fld = name = cur = sub = None
for n, line in enumerate(open(sys.argv[1], encoding="utf-8").read().split("\n"), 1):
    if line.strip() == "" or line.startswith("#"):
        continue
    if not line.startswith(" "):
        m = re.fullmatch(r"([A-Za-z]+):(?: .*)?", line)
        if not m or m.group(1) not in TOP or m.group(1) in seen:
            bad.append("line %d: top-level `%s` is not a unique pnpm section" % (n, line[:40])); continue
        sec = m.group(1); seen.add(sec); continue
    if SRC.search(line):
        bad.append("line %d: a non-registry source" % n)
    if sec == "packages":
        if re.match(r"  [^ ]", line):
            if not ENTRY.fullmatch(line):
                bad.append("line %d: package key is not name@exact-version" % n)
            pkgkeys.add(unq(line.strip()[:-1]))
            entries += 1
        elif re.match(r"    resolution:", line):
            if RES.fullmatch(line): res += 1
            else: bad.append("line %d: resolution is not exactly {integrity: sha512-...}" % n)
    elif sec == "importers":
        if line == "  .:":
            continue
        m = re.fullmatch(r"    (dependencies|devDependencies):", line)
        if m:
            fld = m.group(1); name = None; continue
        m = re.fullmatch(r"      ('?)([^ '\"]+)\1:", line)
        if m and fld:
            name = m.group(2); imp[(fld, name)] = {}; continue
        m = re.fullmatch(r"        (specifier|version): (.+)", line)
        if m and fld and name:
            imp[(fld, name)][m.group(1)] = unq(m.group(2)); continue
        bad.append("line %d: unparsed importers line" % n)
    elif sec == "snapshots":
        m = re.fullmatch(r"  ('?)([^ '\"]+)\1:(?: \{\})?", line)
        if m:
            cur = m.group(2); snap[cur] = []; sub = None; continue
        if cur is None:
            bad.append("line %d: unparsed snapshots line" % n); continue
        if re.fullmatch(r"    (dependencies|optionalDependencies):", line):
            sub = "dep"; continue
        if re.fullmatch(r"    (optional: true|transitivePeerDependencies:)", line):
            sub = "other"; continue
        m = re.fullmatch(r"      ('?)([^ '\"]+)\1: '?([^ '\"]+)'?", line)
        if sub == "dep" and m:
            snap[cur].append("%s@%s" % (m.group(2), m.group(3)) if m.group(3)[:1].isdigit() else m.group(3)); continue
        if sub == "other" and line.startswith("      - "):
            continue
        bad.append("line %d: unparsed snapshots line" % n)
if "packages" not in seen or entries == 0:
    bad.append("no packages section")
if entries != res:
    bad.append("%d package entries but %d registry resolutions" % (entries, res))
try:
    pj = json.load(open(sys.argv[2], encoding="utf-8"))
except ValueError:
    pj = None
roots = []
if isinstance(pj, dict):
    for f_ in ("dependencies", "devDependencies"):
        want = pj.get(f_) or {}
        have = {k[1]: v for k, v in imp.items() if k[0] == f_}
        if set(have) != set(want):
            bad.append("importer %s names differ from package.json" % f_)
        for nm, ent in have.items():
            spec, ver = ent.get("specifier"), ent.get("version")
            if set(ent) != {"specifier", "version"}:
                bad.append("importer %s %s is not {specifier, version}" % (f_, nm)); continue
            if nm in want and spec != want[nm]:
                bad.append("importer %s specifier differs from package.json" % nm)
            key = ver if spec.startswith("npm:") else nm + "@" + ver
            exp = spec[4:] if spec.startswith("npm:") else nm + "@" + spec
            if base(key) != exp:
                bad.append("importer %s version is not the specifier's own" % nm)
            roots.append(key)
else:
    bad.append("package.json unreadable for the lock comparison")
reach, todo = set(), list(roots)
while todo:
    k = todo.pop()
    if k in reach:
        continue
    reach.add(k)
    if k not in snap:
        bad.append("snapshot %s is referenced but missing" % k); continue
    todo += snap[k]
if set(snap) != reach:
    bad.append("snapshots not reachable from the importer")
if pkgkeys != {base(k) for k in reach}:
    bad.append("packages and the reachable snapshots differ")
print("; ".join(bad[:5]))
PYLOCK
)" || lockbad="the lockfile parse did not run"
  [ -z "$lockbad" ] || fail lock-sources "pnpm-lock.yaml: $lockbad"
fi

# strict TypeScript, stripping-compatible
if need tsconfig.json; then
  for opt in strict noUncheckedIndexedAccess exactOptionalPropertyTypes erasableSyntaxOnly verbatimModuleSyntax; do
    [ "$(grep -cE "\"$opt\":" "$d/tsconfig.json")" = 1 ] && grep -Eq "\"$opt\": true" "$d/tsconfig.json" || fail tsconfig "$opt is not true"
  done
fi
if need eslint.config.mjs; then
  grep -Eq '^\s+tseslint\.configs\.strictTypeChecked,' "$d/eslint.config.mjs" || fail lint-preset "eslint.config.mjs lacks strictTypeChecked"
  grep -Eq '^\s+"@typescript-eslint/consistent-type-assertions": \["error", \{ assertionStyle: "never" \}\],' "$d/eslint.config.mjs" || fail lint-preset "type assertions are not banned"
fi

# runtime image: non-root, one pinned FROM, install from the lock, pnpm = packageManager
if need Dockerfile; then
  [ "$(grep -E '^USER ' "$d/Dockerfile" | tail -1)" = 'USER node' ] || fail dockerfile "image does not run as USER node"
  { [ "$(grep -cE '^FROM ' "$d/Dockerfile")" = 1 ] && grep -Eq '^FROM \$\{NODE_IMAGE\}$' "$d/Dockerfile"; } \
    || fail dockerfile "FROM is not the single digest-pinned NODE_IMAGE"
  joined="$(awk '{ if (sub(/\\$/, "")) printf "%s", $0; else print }' "$d/Dockerfile")"
  # EFFECTIVE flags of every `pnpm install` segment: the last flag of a family wins, as in pnpm.
  verdict="$(echo "$joined" | awk '
    { n = split($0, seg, /&&|;|\|\|/)
      for (i = 1; i <= n; i++) if (seg[i] ~ /pnpm install/) {
        installs++; frozen = 0; prod = 0; m = split(seg[i], w, /[ \t]+/)
        for (j = 1; j <= m; j++) {
          if (w[j] == "--frozen-lockfile" || w[j] == "--frozen-lockfile=true") frozen = 1
          if (w[j] == "--no-frozen-lockfile" || w[j] == "--frozen-lockfile=false") frozen = 0
          if (w[j] == "--prod" || w[j] == "--production" || w[j] == "--prod=true" || w[j] == "--production=true") prod = 1
          if (w[j] == "--no-prod" || w[j] == "--dev" || w[j] == "-D" || w[j] == "--prod=false" || w[j] == "--production=false") prod = 0
        }
        if (!frozen) bad = bad " not-frozen"; if (!prod) bad = bad " not-prod"
      } }
    END { if (installs < 1) bad = bad " no-install"; print (bad == "" ? "ok" : bad) }')"
  [ "$verdict" = ok ] || fail dockerfile-lock "effective pnpm install flags in the Dockerfile:$verdict (need frozen lockfile and production only)"
  envs="$(echo "$joined" | grep -oE 'NODE_ENV[= ][^ ]+' | sed 's/NODE_ENV[= ]//' | sort -u | tr '\n' ' ')"
  [ "$envs" = "production " ] || fail dockerfile-env "NODE_ENV in the Dockerfile is '$envs', must be exactly production"
  pm="$(sed -n 's/.*"packageManager": "pnpm@\([0-9][0-9.]*\)".*/\1/p' "$d/package.json" 2>/dev/null)"
  seen="$(echo "$joined" | grep -oE 'pnpm@[^ ]+' | sort -u | tr '\n' ' ')"
  { [ -n "$pm" ] && [ "$seen" = "pnpm@$pm " ]; } || fail dockerfile-pnpm "Dockerfile pnpm ($seen) is not exactly packageManager pnpm@$pm"
fi

# no repo-level pnpm hooks or config (the primer copies none of them, and a gate must never run one)
for f in .pnpmfile.cjs .pnpmfile.mjs .pnpmfile.js .npmrc; do
  [ ! -e "$d/$f" ] || fail pnpm-hooks "$f is present: a pnpmfile runs code at install time, .npmrc can redirect the registry"
done
# every pnpm install/fetch in the build files ignores the pnpmfile and lifecycle scripts
for f in Makefile unit.mk Dockerfile; do
  [ -f "$d/$f" ] || continue
  loose="$(awk '{ if (sub(/\\$/, "")) printf "%s", $0; else print }' "$d/$f" | grep -E 'pnpm (install|fetch)|^INSTALL :=' | grep -vE -e '--ignore-pnpmfile.*--ignore-scripts|--ignore-scripts.*--ignore-pnpmfile' || true)"
  [ -z "$loose" ] || fail install-flags "$f: a pnpm install/fetch lacks --ignore-pnpmfile and --ignore-scripts"
done

# repo data is parsed, never evaluated: no gate script sources image.lock or package.json
if [ -d "$d/gates" ]; then
  src="$(grep -nE '^[[:space:]]*(\.|source)[[:space:]]+[^ ]*(image\.lock|package\.json)' "$d"/gates/*.sh "$d/Makefile" "$d/unit.mk" 2>/dev/null || true)"
  [ -z "$src" ] || fail repo-data-sourced "a gate sources repo data: $(echo "$src" | tr '\n' ' ')"
fi

# secrets in tree (skip dependencies and the lock)
hits="$(grep -rEIl --exclude-dir=node_modules --exclude=pnpm-lock.yaml \
  -e '-----BEGIN [A-Z ]*PRIVATE KEY-----' -e 'AKIA[0-9A-Z]{16}' -e 'gh[pousr]_[A-Za-z0-9]{36}' -e 'xox[abp]-[0-9A-Za-z-]{10,}' "$d" || true)"
[ -z "$hits" ] || fail secrets "secret-looking material in: $(echo "$hits" | tr '\n' ' ')"
[ ! -e "$d/.env" ] || fail secrets ".env is committed"

# env read in one place; every SVC_*/SHUTDOWN_* key documented in the README is parsed by config.ts
if [ -d "$d/src" ]; then
  readers="$(grep -rl 'process\.env' "$d/src" | sed "s#^$d/##" | sort | tr '\n' ' ')"
  [ "$readers" = "src/main.ts src/platform/config.ts " ] || fail env-one-place "process.env read in: $readers"
  if [ -f "$d/README.md" ] && [ -f "$d/src/platform/config.ts" ]; then
    nkeys="$(grep -oE '\b(SVC|SHUTDOWN)_[A-Z_]+\b' "$d/README.md" | sort -u | wc -l | tr -d ' ')"
    [ "$nkeys" -ge 5 ] || fail config-keys "README documents only $nkeys keys"
    for k in $(grep -oE '\b(SVC|SHUTDOWN)_[A-Z_]+\b' "$d/README.md" | sort -u); do
      grep -q "$k" "$d/src/platform/config.ts" || fail config-keys "$k documented but not parsed"
    done
  fi
fi

# manifest names follow the shared svc_ / svc. convention
if [ -f "$d/observability/emitted-metrics.yaml" ]; then
  [ "$(grep -cE '^- name: ' "$d/observability/emitted-metrics.yaml")" -ge 3 ] || fail metric-names "fewer than 3 metrics declared"
  mnames=$(grep -E '^- name: ' "$d/observability/emitted-metrics.yaml")
  grep -qvE '^- name: svc_[a-z_]+$' <<<"$mnames" \
    && fail metric-names "a metric name does not match svc_[a-z_]+"
fi
[ -f "$d/observability/spans.yaml" ] || fail files "missing observability/spans.yaml"

# alert rules: this module SHIPS alert rules, so observability/ is a closed set of files and a rules file is REQUIRED (deleting
# observability/alerts/ is RED); its sibling test, the digest-pinned promtool image, the RUNBOOK headings (an alert's runbook
# annotation must point at its OWN heading) and the per-alert severity and firing + quiet cases must all agree
if [ -d "$d/observability" ]; then
  arbad="$(python3 -I -B - "$d" <<'PYAR'
import os, re, sys
d = sys.argv[1]
bad = []
def read(rel):
    try:
        return open(os.path.join(d, rel), encoding="utf-8").read()
    except OSError:
        return None
top = sorted(os.listdir(os.path.join(d, "observability")))
bad += ["observability/%s is outside the allowlist" % n for n in top
        if n not in ("emitted-metrics.yaml", "spans.yaml", "image.lock", "RUNBOOK.md", "alerts")]
adir = os.path.join(d, "observability", "alerts")
anames = sorted(os.listdir(adir)) if os.path.isdir(adir) else []
bad += ["observability/alerts/%s is not <name>.rules.yml or <name>.rules.test.yml" % n for n in anames
        if not re.fullmatch(r"[a-z-]+\.rules(\.test)?\.yml", n) or not os.path.isfile(os.path.join(adir, n))]
rules = [n for n in anames if re.fullmatch(r"[a-z-]+\.rules\.yml", n)]
tests = [n for n in anames if re.fullmatch(r"[a-z-]+\.rules\.test\.yml", n)]
def yl(src):
    return [(len(x) - len(x.lstrip()), x.strip()) for x in src.splitlines() if x.strip() and not x.lstrip().startswith("#")]
def test_cases(tl):
    """(alertname, fired) per alert_rule_test item, whatever the key order inside the item"""
    out, i = [], 0
    while i < len(tl):
        if tl[i][1] != "alert_rule_test:" or i + 1 >= len(tl) or not tl[i + 1][1].startswith("- "):
            i += 1; continue
        ii, k, items = tl[i + 1][0], i + 1, []
        while k < len(tl):
            ind, tx = tl[k]
            if ind < ii or (ind == ii and not tx.startswith("- ")): break
            if ind == ii: items.append([])
            items[-1].append(k)
            k += 1
        for it in items:
            name, fired = None, None
            for k2 in it:
                ind, tx = tl[k2]
                if k2 == it[0]: tx, ind = tx[2:], ii + 2
                if ind != ii + 2: continue
                m = re.fullmatch(r"alertname: (\S+)", tx)
                if m: name = m.group(1)
                if tx.startswith("exp_alerts:"):
                    rest = re.sub(r"(^|\s)#.*", "", tx[len("exp_alerts:"):]).strip()  # an inline comment is cut at the first " #" (also inside a quoted flow-list string: that can only leave a still-"[" value, never turn a list into "[ ]")
                    nxt = tl[k2 + 1] if k2 + 1 < len(tl) else (0, "")
                    if re.fullmatch(r"\[\s*\]", rest): fired = False
                    elif rest.startswith("[") or (rest == "" and nxt[1].startswith("- ") and nxt[0] >= ii + 2): fired = True
                    else: fired = None  # bare, null or ~: promtool reads them as "no alerts" but the module wants a stated quiet case
            if name is not None: out.append((name, fired))
        i = k
    return out
def rule_items(src):
    """per rule list item (after `rules:`): alert name, severity under labels, runbook inside annotations; `alert:` may be any key of the item"""
    items, iind, cur, ann, lab, scal, inrules = [], None, None, None, None, None, False
    for ind, tx in yl(src):
        if tx == "rules:": inrules = True; continue
        if not inrules: continue
        if iind is None:
            if not tx.startswith("- "): continue
            iind = ind
        if ind == iind and tx.startswith("- "):
            cur = {"alert": None, "sev": None, "rb": None}; items.append(cur); ann = lab = scal = None
            tx, ind = tx[2:], iind + 2
        if cur is None: continue
        if scal is not None:
            if ind > scal: continue
            scal = None
        if ann is not None and ind <= ann: ann = None
        if lab is not None and ind <= lab: lab = None
        if ind == iind + 2:
            m = re.fullmatch(r"alert: (\S+)", tx)
            if m: cur["alert"] = m.group(1); continue
            if tx == "annotations:": ann = ind; continue
            if tx == "labels:": lab = ind; continue
            m = re.fullmatch(r"labels: \{(?:[^{}]*, *)?severity: ([a-z]+)(?:, *[^{}]*)?\}", tx)
            if m: cur["sev"] = m.group(1); continue
            if re.fullmatch(r"[A-Za-z_]+: [|>][-+]?", tx): scal = ind; continue
        if lab is not None and ind > lab:
            m = re.fullmatch(r"severity: ([a-z]+)", tx)
            if m: cur["sev"] = m.group(1)
        if ann is not None and ind > ann:
            m = re.fullmatch(r"runbook: ([\"'])(\S+)\1", tx)
            if m: cur["rb"] = m.group(2)
            if re.fullmatch(r"[A-Za-z_]+: [|>][-+]?", tx): scal = ind
    return [x for x in items if x["alert"] is not None]
for tf in tests:
    if tf.replace(".rules.test.yml", ".rules.yml") not in rules:
        bad.append("%s has no sibling rules file" % tf)
if not rules:
    bad.append("observability/alerts/ has no <name>.rules.yml: this module ships alert rules")
else:
    lock = {}
    for ln in (read("observability/image.lock") or "").splitlines():
        m = re.fullmatch(r"\s*(prometheus\.(?:image|tag|digest))\s*=\s*(\S+)\s*", ln)
        if m: lock.setdefault(m.group(1), []).append(m.group(2))
    for k in ("prometheus.image", "prometheus.tag", "prometheus.digest"):
        if len(lock.get(k, [])) != 1: bad.append("observability/image.lock needs exactly one %s line" % k)
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", (lock.get("prometheus.digest") or [""])[0]):
        bad.append("observability/image.lock prometheus.digest is not sha256: + 64 hex")
    if "latest" in lock.get("prometheus.tag", []): bad.append("observability/image.lock prometheus.tag must not be latest")
    runbook = read("observability/RUNBOOK.md")
    if runbook is None: bad.append("observability/RUNBOOK.md is missing")
    anchors, fence = set(), None  # fence: (char, length) of the open CommonMark fence
    for ln in (runbook or "").splitlines():
        if fence is not None:
            fm = re.fullmatch(r" {0,3}(`{3,}|~{3,})[ \t]*", ln)
            if fm and fm.group(1)[0] == fence[0] and len(fm.group(1)) >= fence[1]: fence = None
            continue
        fm = re.match(r" {0,3}(`{3,}|~{3,})(.*)", ln)
        if fm and not (fm.group(1)[0] == "`" and "`" in fm.group(2)): fence = (fm.group(1)[0], len(fm.group(1))); continue
        m = re.fullmatch(r"## (.+?)\s*", ln)
        if m: anchors.add(re.sub(r" ", "-", re.sub(r"[^a-z0-9 -]", "", m.group(1).lower())))
    for rf in rules:
        tf = rf.replace(".rules.yml", ".rules.test.yml")
        tsrc = read("observability/alerts/" + tf)
        fired, quiet, undecl = set(), set(), []
        if tsrc is None: bad.append("%s has no sibling %s" % (rf, tf))
        else:
            tl = yl(tsrc)
            entries, inlist = [], False
            for ind, tx in tl:
                if ind == 0 and tx == "rule_files:": inlist = True; continue
                if inlist and ind == 0 and not tx.startswith("- "): inlist = False
                if inlist and tx.startswith("- "): entries.append(tx[2:].strip().strip("\"'"))
            if entries != [rf]: bad.append("%s rule_files must list exactly %s (found %s)" % (tf, rf, entries))
            for nm, fi in test_cases(tl):
                if fi is None:
                    if nm not in undecl: undecl.append(nm)
                else: (fired if fi else quiet).add(nm)
            for nm in undecl: bad.append("%s: the alert_rule_test for %s has no exp_alerts: add `exp_alerts: []` (a quiet case) or `exp_alerts:` with the list of expected alerts (a firing case)" % (tf, nm))
        its = rule_items(read("observability/alerts/" + rf) or "")
        if not its: bad.append("%s holds no alert" % rf)
        for it in its:
            name, rb = it["alert"], it["rb"]
            if rb != "RUNBOOK.md#" + name.lower(): bad.append("alert %s has no runbook annotation RUNBOOK.md#%s (its own anchor) inside its annotations" % (name, name.lower()))
            elif name.lower() not in anchors: bad.append("alert %s has no ## %s heading in RUNBOOK.md" % (name, name))
            if it["sev"] is None: bad.append("alert %s has no severity under its labels" % name)
            if tsrc is not None and name not in undecl and name not in fired: bad.append("alert %s has no firing case (a test with non-empty exp_alerts) in %s" % (name, tf))
            if tsrc is not None and name not in undecl and name not in quiet: bad.append("alert %s has no quiet case (a test with empty exp_alerts) in %s" % (name, tf))
print("; ".join(bad))
PYAR
)" || arbad="the alert-rules parse did not run"
  [ -z "$arbad" ] || fail alert-rules "$arbad"
fi

# workflow-schedule: the unit workflow defines no `schedule:` or `cron:` trigger (no scheduled workflows anywhere: the dependency audit
# runs in `make verify`, which the workflow runs on every pull request and push). The workflow sits in the unit (single layout) or at the
# repository root two levels above it (monorepo); a unit with neither has nothing to check here.
for wfc in "$d/.github/workflows/node-unit.yml" "$d/../../.github/workflows/node-unit.yml"; do
  if [ -f "$wfc" ]; then
    if grep -Eq '^[[:space:]]*schedule:|\bcron:' "$wfc"; then
      fail workflow-schedule "the workflow defines a schedule (no scheduled workflows: the audit runs in make verify on every pull request and push)"
    fi
    break
  fi
done

if [ "$fails" -eq 0 ]; then echo "service-node-check: ok"; else echo "service-node-check: FAIL $fails"; exit 1; fi
