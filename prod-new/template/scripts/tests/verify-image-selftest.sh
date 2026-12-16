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
[[ "$fails" -eq 0 ]] || { printf 'verify-image-selftest: %s FAIL\n' "$fails" >&2; exit 1; }
echo "verify-image-selftest: all cases ok"
