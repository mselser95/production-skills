#!/usr/bin/env bash
# service-node-check.sh [unit-dir]: hermetic static check of the Node service template (no docker, no
# network, seconds). Default dir: the module's template/. Prints `FAIL <rule>: <why>` per violation and
# `service-node-check: ok|FAIL n`. Rules: exact pins, digest-pinned images, install policy, strict
# tsconfig, lint preset, non-root image, no secrets in tree, env read in one place, manifest names.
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
  grep -qE '"(overrides|resolutions)"|"pnpm": \{' "$d/package.json" && fail exact-pins "overrides/resolutions bypass the pins"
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
  extra="$(grep -E '^[A-Za-z]' "$d/pnpm-workspace.yaml" | cut -d: -f1 | sort -u \
    | grep -vxE 'engineStrict|strictPeerDependencies|strictDepBuilds|onlyBuiltDependencies|blockExoticSubdeps|minimumReleaseAge|trustPolicy' || true)"
  [ -z "$extra" ] || fail workspace-keys "key outside the allowlist: $(echo "$extra" | tr '\n' ' ')"
  one "$d/pnpm-workspace.yaml" '^strictDepBuilds: true$' || fail strict-builds "strictDepBuilds is not true (once)"
fi
need pnpm-lock.yaml >/dev/null || true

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

if [ "$fails" -eq 0 ]; then echo "service-node-check: ok"; else echo "service-node-check: FAIL $fails"; exit 1; fi
