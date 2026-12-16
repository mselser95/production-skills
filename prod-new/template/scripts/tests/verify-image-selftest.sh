#!/usr/bin/env bash
# verify-image-selftest.sh -- prove scripts/verify-image.sh can FAIL. A STUB
# verifier plays the attestation store: it holds one attestation (digest D1,
# signed by workflow IDENT) and answers like `gh attestation verify` would.
# Hermetic: no network, no gh. Also drives `check-wiring` over fixture trees.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
gate="${VERIFY_IMAGE_GATE:-$here/verify-image.sh}"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fails=0
D1=$(printf 'a%.0s' $(seq 64)); D2=$(printf 'b%.0s' $(seq 64))
IDENT="o/r/.github/workflows/build-attest.yaml"
cat > "$tmp/stub" <<STUB
#!/usr/bin/env bash
subj=\$1; shift
signer=""; sref=""; deny=0; while [ \$# -gt 0 ]; do case "\$1" in --signer-workflow) signer=\$2;; --source-ref) sref=\$2;; --deny-self-hosted-runners) deny=1;; esac; shift; done
[ "\${STUB_EMPTY:-}" = 1 ] && exit 0
case "\$subj" in *@sha256:$D1) ;; *@sha256:*) echo "no attestations found for subject \$subj" >&2; exit 1 ;; esac
[ "\$signer" = "$IDENT" ] || { echo "verification failed: signer workflow \$signer does not match" >&2; exit 1; }
[ "\$sref" = "\${STUB_ATT_REF:-refs/heads/main}" ] || { echo "verification failed: source ref \$sref does not match" >&2; exit 1; }
[ "\${STUB_SELFHOSTED:-}" = 1 ] && [ "\$deny" = 1 ] && { echo "verification failed: self-hosted runner" >&2; exit 1; }
cert='"certificate":{"buildTrigger":"'\${STUB_TRIGGER:-push}'","sourceRepositoryRef":"refs/heads/main"}'
[ "\${STUB_LEGACY:-}" = 1 ] && cert='"certificate":{"githubWorkflowTrigger":"'\${STUB_TRIGGER:-push}'"}'
[ "\${STUB_NOTRIG:-}" = 1 ] && cert='"certificate":{"issuer":"https://token.actions.githubusercontent.com"}'
[ "\${STUB_LIAR:-}" = 1 ] && { echo '[{"verificationResult":{"statement":{"subject":[{"digest":{"sha256":"$D2"}}]},"signature":{'"\$cert"'}}}]'; exit 0; }
echo '[{"attestation":{},"verificationResult":{"mediaType":"application/vnd.dev.sigstore.verificationresult+json;version=0.1","statement":{"subject":[{"name":"ghcr.io/o/r","digest":{"sha256":"$D1"}}]},"signature":{'"\$cert"'},"verifiedTimestamps":[]}}]'
STUB
chmod +x "$tmp/stub"

case_() { # name want sub env-assignment|- -- args...
  local name=$1 want=$2 sub=$3 envs=$4; shift 4
  local rc=0
  env ${envs/#-/X=1} ATTEST_VERIFIER="$tmp/stub" bash "$gate" "$@" >"$tmp/$name.out" 2>"$tmp/$name.err" || rc=$?
  if [[ "$rc" -ne "$want" ]]; then printf 'FAIL  %s: want rc=%s got rc=%s\n' "$name" "$want" "$rc" >&2; fails=$((fails+1)); return; fi
  if [[ "$sub" != - ]] && ! grep -qi -- "$sub" "$tmp/$name.err"; then printf 'FAIL  %s: stderr lacks "%s"\n' "$name" "$sub" >&2; fails=$((fails+1)); return; fi
  printf 'ok    %s\n' "$name"
}
img="ghcr.io/o/r@sha256:$D1"
case_ right-identity     0 -            -            verify "$img" --repo o/r
case_ explicit-identity  0 -            -            verify "$img" --repo o/r --signer-workflow "$IDENT"
case_ wrong-identity     1 "FAILED"     -            verify "$img" --repo o/r --signer-workflow o/r/.github/workflows/evil.yaml
case_ other-repo-default 1 "FAILED"     -            verify "$img" --repo x/y
case_ no-attestation     1 "NO attestation" -        verify "ghcr.io/o/r@sha256:$D2" --repo o/r
case_ digest-mismatch    1 "digest mismatch" STUB_LIAR=1 verify "$img" --repo o/r
case_ silent-pass        1 "empty verdict" STUB_EMPTY=1 verify "$img" --repo o/r
case_ other-ref          1 "FAILED"     STUB_ATT_REF=refs/heads/feature verify "$img" --repo o/r
case_ release-ref-set    0 -            "VERIFY_SOURCE_REF=refs/heads/rel STUB_ATT_REF=refs/heads/rel" verify "$img" --repo o/r
case_ self-hosted        1 "FAILED"     STUB_SELFHOSTED=1 verify "$img" --repo o/r
case_ pr-trigger         1 "trigger 'pull_request'" STUB_TRIGGER=pull_request verify "$img" --repo o/r
case_ prt-trigger        1 "pull_request_target" STUB_TRIGGER=pull_request_target verify "$img" --repo o/r
case_ push-trigger       0 -            STUB_TRIGGER=push verify "$img" --repo o/r
case_ no-trigger-field   1 "no buildTrigger" STUB_NOTRIG=1 verify "$img" --repo o/r
case_ no-trigger-optout  0 "WARNING"    "STUB_NOTRIG=1 VERIFY_ALLOW_MISSING_TRIGGER=1" verify "$img" --repo o/r
case_ legacy-trig-push   0 -            STUB_LEGACY=1 verify "$img" --repo o/r
case_ legacy-trig-pr     1 "pull_request" "STUB_LEGACY=1 STUB_TRIGGER=pull_request" verify "$img" --repo o/r
case_ bad-ref            2 "VERIFY_SOURCE_REF" VERIFY_SOURCE_REF=main verify "$img" --repo o/r
case_ tag-refused        2 "mutable"    -            verify ghcr.io/o/r:latest --repo o/r
case_ no-repo            2 -            -            verify "$img"
# the verifier must be handed the signer pin and the digest subject
printf '#!/usr/bin/env bash\necho "$*" | tee "$0.args"\n' > "$tmp/rec"; chmod +x "$tmp/rec"
ATTEST_VERIFIER="$tmp/rec" bash "$gate" verify "$img" --repo o/r >/dev/null 2>&1 || true
args_seen=$(cat "$tmp/rec.args")
grep -q -- "oci://$img" <<<"$args_seen" || { echo "FAIL  subject-forwarded" >&2; fails=$((fails+1)); }
grep -q -- "--source-ref refs/heads/main" <<<"$args_seen" || { echo "FAIL  source-ref-forwarded" >&2; fails=$((fails+1)); }
grep -q -- "--deny-self-hosted-runners" <<<"$args_seen" || { echo "FAIL  deny-flag-forwarded" >&2; fails=$((fails+1)); }
grep -q -- "--signer-workflow $IDENT" <<<"$args_seen" || { echo "FAIL  default-signer-forwarded" >&2; fails=$((fails+1)); }

# check-wiring over fixture trees
wire() { # name want tree-builder
  local name=$1 want=$2 d="$tmp/w-$1" rc=0; mkdir -p "$d/.github/workflows"; shift 2
  "$@" "$d"
  bash "$gate" check-wiring "$d" >"$d/out" 2>&1 || rc=$?
  if [[ "$rc" -ne "$want" ]]; then printf 'FAIL  wiring-%s: want rc=%s got rc=%s\n' "$name" "$want" "$rc" >&2; fails=$((fails+1)); return; fi
  printf 'ok    wiring-%s\n' "$name"
}
t_none()      { printf 'jobs:\n  b:\n    steps:\n      - run: echo hi\n' > "$1/.github/workflows/ci.yaml"; }
t_comment()   { printf 'jobs:\n  b:\n    steps:\n      # a deploy step runs kubectl apply\n      - run: echo hi\n' > "$1/.github/workflows/ci.yaml"; }
t_unverified(){ printf 'jobs:\n  deploy:\n    steps:\n      - run: kubectl apply -f k.yaml\n' > "$1/.github/workflows/cd.yaml"; }
t_verified()  { printf 'jobs:\n  deploy:\n    steps:\n      - run: bash scripts/verify-image.sh verify "$IMG" --repo "$R"\n      - run: kubectl apply -f k.yaml\n' > "$1/.github/workflows/cd.yaml"; }
t_mk_bad()    { printf 'deploy:\n\thelm upgrade x ./c\n' > "$1/Makefile"; }
t_mk_ok()     { printf 'deploy:\n\tbash scripts/verify-image.sh verify $(IMAGE) --repo o/r\n\thelm upgrade x ./c\n' > "$1/Makefile"; }
wire no-deploy 0 t_none
wire comment-only 0 t_comment
wire unverified-deploy 1 t_unverified
wire verified-deploy 0 t_verified
wire makefile-deploy-unverified 1 t_mk_bad
wire makefile-deploy-verified 0 t_mk_ok
# RELEASE PATH: a workflow that pushes an image needs a verify job AND a scan job bound to the pushed digest,
# every later job needs both, and a TAG-triggered one needs a reachability gate before the push. rel_good is
# the shape release.yaml has; each other fixture breaks ONE thing.
SIGNER='--signer-workflow o/r/.github/workflows/build-attest.yaml'
rel() { # tag(1|0) push gate(1|0) verify-needs verify-binding verify-flag scan-binding publish-needs
  local tag=$1 push=$2 gate=$3 vn=$4 vb=$5 vf=$6 sb=$7 pn=$8
  if [[ "$tag" == 1 ]]; then printf 'on:\n  push:\n    tags: ["v*"]\n'; else printf 'on:\n  push:\n    branches: [main]\n'; fi
  printf 'jobs:\n'
  if [[ "$gate" == 1 ]]; then printf '  gate:\n    steps:\n      - run: git merge-base --is-ancestor "$GITHUB_SHA" origin/main\n'; fi
  printf '  build:\n'; [[ "$gate" == 1 ]] && printf '    needs: [gate]\n'
  printf '    uses: ./.github/workflows/build-attest.yaml\n    with:\n      push: %s\n' "$push"
  printf '  verify:\n    needs: %s\n    steps:\n      - run: bash scripts/verify-image.sh verify "ghcr.io/x@${DIGEST}" --repo o/r %s\n        env:\n          DIGEST: ${{ %s }}\n' "$vn" "$vf" "$vb"
  printf '  scan:\n    needs: [build]\n    steps:\n      - run: bash scripts/vuln-scan.sh out\n        env:\n          VULN_SCAN_IMAGE_DIGEST: ${{ %s }}\n' "$sb"
  printf '  publish:\n    needs: %s\n    steps:\n      - run: echo ship\n' "$pn"
}
GOODPN='[build, verify, scan]'
t_rel_good()      { rel 1 true 1 '[build]' needs.build.outputs.digest "$SIGNER" needs.build.outputs.digest "$GOODPN" > "$1/.github/workflows/release.yaml"; }
t_rel_noverify()  { printf 'jobs:\n  build:\n    uses: ./.github/workflows/build-attest.yaml\n    with:\n      push: true\n  publish:\n    needs: [build]\n    steps:\n      - run: echo ship\n' > "$1/.github/workflows/release.yaml"; }
t_rel_wrongdig()  { rel 1 true 1 '[build]' github.sha "$SIGNER" needs.build.outputs.digest "$GOODPN" > "$1/.github/workflows/release.yaml"; }
t_rel_nosigner()  { rel 1 true 1 '[build]' needs.build.outputs.digest '' needs.build.outputs.digest "$GOODPN" > "$1/.github/workflows/release.yaml"; }
t_rel_pubskipsv() { rel 1 true 1 '[build]' needs.build.outputs.digest "$SIGNER" needs.build.outputs.digest '[build, scan]' > "$1/.github/workflows/release.yaml"; }
t_rel_pubskipss() { rel 1 true 1 '[build]' needs.build.outputs.digest "$SIGNER" needs.build.outputs.digest '[build, verify]' > "$1/.github/workflows/release.yaml"; }
t_rel_verifyfree(){ rel 1 true 1 '[]' needs.build.outputs.digest "$SIGNER" needs.build.outputs.digest "$GOODPN" > "$1/.github/workflows/release.yaml"; }
t_rel_scanwrong() { rel 1 true 1 '[build]' needs.build.outputs.digest "$SIGNER" github.sha "$GOODPN" > "$1/.github/workflows/release.yaml"; }
t_rel_nogate()    { rel 1 true 0 '[build]' needs.build.outputs.digest "$SIGNER" needs.build.outputs.digest "$GOODPN" > "$1/.github/workflows/release.yaml"; }
t_rel_nopush()    { rel 1 false 0 '[build]' needs.build.outputs.digest "$SIGNER" needs.build.outputs.digest '[build]' > "$1/.github/workflows/release.yaml"; }
t_rel_branch()    { rel 0 true 0 '[build]' needs.build.outputs.digest "$SIGNER" needs.build.outputs.digest "$GOODPN" > "$1/.github/workflows/release.yaml"; }
t_rel_listneeds() { rel 1 true 1 '[build]' needs.build.outputs.digest "$SIGNER" needs.build.outputs.digest "$GOODPN" | sed 's/^    needs: \[build, verify, scan\]$/    needs:\n      - build\n      - verify\n      - scan/' > "$1/.github/workflows/release.yaml"; }
t_rel_pkgwrite()  { printf 'on:\n  push:\n    tags: ["v*"]\njobs:\n  build:\n    permissions:\n      packages: write\n    uses: ./.github/workflows/release-build.yaml\n  publish:\n    needs: [build]\n    steps:\n      - run: echo ship\n' > "$1/.github/workflows/release.yaml"; }
t_rel_dockerpush(){ printf 'jobs:\n  ship:\n    steps:\n      - run: docker push ghcr.io/x:1\n' > "$1/.github/workflows/release.yaml"; }
wire release-verified 0 t_rel_good
wire release-block-needs-list 0 t_rel_listneeds
wire release-branch-push-needs-no-tag-gate 0 t_rel_branch
wire release-no-verify-job 1 t_rel_noverify
wire release-verify-wrong-digest 1 t_rel_wrongdig
wire release-verify-no-signer-workflow 1 t_rel_nosigner
wire release-publish-skips-verify 1 t_rel_pubskipsv
wire release-publish-skips-scan 1 t_rel_pubskipss
wire release-verify-not-after-build 1 t_rel_verifyfree
wire release-scan-not-bound-to-pushed-digest 1 t_rel_scanwrong
wire release-tag-without-reachability-gate 1 t_rel_nogate
wire release-no-push-needs-nothing 0 t_rel_nopush
wire release-docker-push-unverified 1 t_rel_dockerpush
wire release-packages-write-caller-unverified 1 t_rel_pkgwrite
[[ "$fails" -eq 0 ]] || { printf 'verify-image-selftest: %s FAIL\n' "$fails" >&2; exit 1; }
echo "verify-image-selftest: all cases ok"
