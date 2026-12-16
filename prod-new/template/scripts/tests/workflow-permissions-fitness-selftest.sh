#!/usr/bin/env bash
# workflow-permissions-fitness-selftest.sh -- prove scripts/workflow-permissions-fitness.sh
# can FAIL: drives the real script against crafted workflows, both directions.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
gate="$here/workflow-permissions-fitness.sh"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
sha=0123456789abcdef0123456789abcdef01234567
fails=0

# case <name> <expect:0|1> <workflow text on stdin>
case_() {
  local name=$1 want=$2 d="$tmp/$1"
  mkdir -p "$d"; cat > "$d/w.yaml"
  local rc=0
  bash "$gate" "$d" >/dev/null 2>&1 || rc=$?
  if [[ "$rc" -ne "$want" ]]; then
    printf 'FAIL  %s: want rc=%s got rc=%s\n' "$name" "$want" "$rc" >&2; fails=$((fails+1))
  else
    printf 'ok    %s\n' "$name"
  fi
}

case_ base-ok 0 <<EOF2
on: push
permissions:
  contents: read
jobs:
  a:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@${sha}
      - run: echo hi
EOF2
case_ empty-map-ok 0 <<EOF2
on: push
permissions: {}
jobs:
  a:
    steps:
      - run: echo hi
EOF2
case_ attest-ok 0 <<EOF2
on: push
permissions:
  contents: read
jobs:
  a:
    permissions:
      id-token: write
      contents: read
      attestations: write
    steps:
      - uses: actions/attest-build-provenance@${sha} # v1
EOF2
case_ oidc-aws-ok 0 <<EOF2
on: push
permissions:
  contents: read
jobs:
  a:
    permissions:
      id-token: write # comment
      contents: read
    steps:
      - uses: aws-actions/configure-aws-credentials@${sha}
EOF2
case_ env-passthrough-ok 0 <<EOF2
on: push
permissions:
  contents: read
jobs:
  a:
    steps:
      - env:
          T: \${{ github.event.pull_request.title }}
        run: |
          echo "\$T"
EOF2
case_ no-top-perms-red 1 <<EOF2
on: push
jobs:
  a:
    steps:
      - run: echo hi
EOF2
case_ write-all-top-red 1 <<EOF2
on: push
permissions: write-all
jobs:
  a:
    steps:
      - run: echo hi
EOF2
case_ write-all-job-red 1 <<EOF2
on: push
permissions:
  contents: read
jobs:
  a:
    permissions: write-all
    steps:
      - run: echo hi
EOF2
case_ top-write-red 1 <<EOF2
on: push
permissions:
  contents: write
jobs:
  a:
    steps:
      - run: echo hi
EOF2
case_ unjustified-idtoken-red 1 <<EOF2
on: push
permissions:
  contents: read
jobs:
  a:
    permissions:
      id-token: write
    steps:
      - uses: actions/checkout@${sha}
EOF2
case_ attest-perm-wrong-action-red 1 <<EOF2
on: push
permissions:
  contents: read
jobs:
  a:
    permissions:
      attestations: write
    steps:
      - uses: actions/checkout@${sha}
EOF2
case_ elevation-in-other-job-red 1 <<EOF2
on: push
permissions:
  contents: read
jobs:
  a:
    steps:
      - uses: actions/attest-build-provenance@${sha}
  b:
    permissions:
      attestations: write
    steps:
      - run: echo hi
EOF2
case_ contents-write-job-red 1 <<EOF2
on: push
permissions:
  contents: read
jobs:
  a:
    permissions:
      contents: write
    steps:
      - uses: actions/checkout@${sha}
EOF2
case_ prt-red 1 <<EOF2
on:
  pull_request_target:
permissions:
  contents: read
jobs:
  a:
    steps:
      - run: echo hi
EOF2
case_ inject-inline-red 1 <<EOF2
on: push
permissions:
  contents: read
jobs:
  a:
    steps:
      - run: echo "\${{ github.event.pull_request.title }}"
EOF2
case_ inject-block-red 1 <<EOF2
on: push
permissions:
  contents: read
jobs:
  a:
    steps:
      - name: x
        run: |
          set -e
          echo "\${{ github.event.pull_request.title }}"
EOF2
case_ inject-headref-red 1 <<EOF2
on: push
permissions:
  contents: read
jobs:
  a:
    steps:
      - run: git checkout \${{ github.head_ref }}
EOF2
# rule 6: an image build must be attested by its digest
case_ image-attested-ok 0 <<EOF2
on: push
permissions:
  contents: read
jobs:
  a:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write
      attestations: write
    steps:
      - id: build
        uses: docker/build-push-action@${sha}
        with:
          push: false
      - uses: actions/attest-build-provenance@${sha}
        with:
          subject-name: svc-image
          subject-digest: \${{ steps.build.outputs.digest }}
EOF2
case_ image-no-attest-red 1 <<EOF2
on: push
permissions:
  contents: read
jobs:
  a:
    runs-on: ubuntu-latest
    permissions:
      contents: read
    steps:
      - id: build
        uses: docker/build-push-action@${sha}
        with:
          push: false
EOF2
case_ image-attest-wrong-id-red 1 <<EOF2
on: push
permissions:
  contents: read
jobs:
  a:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write
      attestations: write
    steps:
      - id: build
        uses: docker/build-push-action@${sha}
        with:
          push: false
      - uses: actions/attest-build-provenance@${sha}
        with:
          subject-name: svc-image
          subject-digest: \${{ steps.other.outputs.digest }}
EOF2
case_ image-attest-path-not-digest-red 1 <<EOF2
on: push
permissions:
  contents: read
jobs:
  a:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write
      attestations: write
    steps:
      - id: build
        uses: docker/build-push-action@${sha}
        with:
          push: false
      - uses: actions/attest-build-provenance@${sha}
        with:
          subject-name: svc-image
          subject-path: svc-bin
EOF2
case_ image-build-no-id-red 1 <<EOF2
on: push
permissions:
  contents: read
jobs:
  a:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write
      attestations: write
    steps:
      - uses: docker/build-push-action@${sha}
        with:
          push: false
      - uses: actions/attest-build-provenance@${sha}
        with:
          subject-name: svc-image
          subject-digest: \${{ steps.build.outputs.digest }}
EOF2
# job-scoped: an attest in ANOTHER job does not cover this job's build
case_ image-attest-in-other-job-red 1 <<EOF2
on: push
permissions:
  contents: read
jobs:
  a:
    runs-on: ubuntu-latest
    permissions:
      contents: read
    steps:
      - id: build
        uses: docker/build-push-action@${sha}
        with:
          push: false
  b:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write
      attestations: write
    steps:
      - uses: actions/attest-build-provenance@${sha}
        with:
          subject-name: svc-image
          subject-digest: \${{ steps.build.outputs.digest }}
EOF2

# multi-file: the second file lacks permissions (the per-file reset must hold)
mkdir -p "$tmp/two"
printf 'on: push\npermissions:\n  contents: read\njobs:\n  a:\n    steps:\n      - run: echo\n' > "$tmp/two/a.yaml"
printf 'on: push\njobs:\n  a:\n    steps:\n      - run: echo\n' > "$tmp/two/b.yaml"
if bash "$gate" "$tmp/two" >/dev/null 2>&1; then printf 'FAIL  two-files-second-bare green\n' >&2; fails=$((fails+1)); else printf 'ok    two-files-second-bare red\n'; fi

mkdir -p "$tmp/empty"
if bash "$gate" "$tmp/empty" >/dev/null 2>&1; then printf 'FAIL  zero-files green\n' >&2; fails=$((fails+1)); else printf 'ok    zero-files red\n'; fi
mkdir -p "$tmp/nojobs"; printf 'on: push\npermissions:\n  contents: read\n' > "$tmp/nojobs/w.yaml"
if bash "$gate" "$tmp/nojobs" >/dev/null 2>&1; then printf 'FAIL  zero-jobs green\n' >&2; fails=$((fails+1)); else printf 'ok    zero-jobs red\n'; fi

# --strict-run-exprs: ANY ${{ }} in a run: is a finding; the default mode leaves a non-event expression alone; env: use is clean
strict_() {
  local name=$1 want=$2 d="$tmp/$1" rc=0
  mkdir -p "$d"; cat > "$d/w.yaml"
  bash "$gate" --strict-run-exprs "$d" >/dev/null 2>&1 || rc=$?
  if [[ "$rc" -ne "$want" ]]; then printf 'FAIL  %s: want rc=%s got rc=%s\n' "$name" "$want" "$rc" >&2; fails=$((fails+1)); else printf 'ok    %s\n' "$name"; fi
}
strict_ strict-matrix-in-run-red 1 <<EOF2
on: push
permissions:
  contents: read
jobs:
  a:
    strategy:
      matrix:
        shard: [0, 1]
    steps:
      - run: bash x.sh "\${{ matrix.shard }}/4"
EOF2
strict_ strict-matrix-in-block-run-red 1 <<EOF2
on: push
permissions:
  contents: read
jobs:
  a:
    steps:
      - run: |
          if [ "\${{ github.event_name }}" = push ]; then echo hi; fi
EOF2
strict_ strict-env-bound-clean 0 <<EOF2
on: push
permissions:
  contents: read
jobs:
  a:
    strategy:
      matrix:
        shard: [0, 1]
    steps:
      - name: shard \${{ matrix.shard }}
        if: \${{ matrix.shard == 0 }}
        env:
          SHARD: \${{ matrix.shard }}
        run: bash x.sh "\$SHARD/4"
EOF2
case_ nonstrict-matrix-in-run-green 0 <<EOF2
on: push
permissions:
  contents: read
jobs:
  a:
    steps:
      - run: bash x.sh "\${{ matrix.shard }}/4"
EOF2

# --require-image-scan (rule 8): the built image must be scanned by the attested digest.
scan_() {
  local name=$1 want=$2 d="$tmp/$1" rc=0
  mkdir -p "$d"; cat > "$d/w.yaml"
  bash "$gate" --require-image-scan "$d" >/dev/null 2>&1 || rc=$?
  if [[ "$rc" -ne "$want" ]]; then printf 'FAIL  %s: want rc=%s got rc=%s\n' "$name" "$want" "$rc" >&2; fails=$((fails+1)); else printf 'ok    %s\n' "$name"; fi
}
scan_wf() { # scan_wf <outputs-block> <run> <digest-env-value>
cat <<EOF2
on: push
permissions:
  contents: read
jobs:
  build:
    outputs:
$1
    permissions:
      id-token: write
      attestations: write
      contents: read
    steps:
      - id: b
        uses: docker/build-push-action@${sha}
      - uses: actions/attest-build-provenance@${sha}
        with:
          subject-digest: \${{ steps.b.outputs.digest }}
  scan:
    needs: [build]
    steps:
      - run: $2
        env:
          VULN_SCAN_IMAGE_DIGEST: $3
EOF2
}
scan_ scan-wired-green 0 < <(scan_wf '      digest: ${{ steps.b.outputs.digest }}' 'bash scripts/vuln-scan.sh out' '${{ needs.build.outputs.digest }}')
scan_ scan-run-missing-red 1 < <(scan_wf '      digest: ${{ steps.b.outputs.digest }}' 'echo skip' '${{ needs.build.outputs.digest }}')
scan_ scan-digest-is-sha-red 1 < <(scan_wf '      digest: ${{ steps.b.outputs.digest }}' 'bash scripts/vuln-scan.sh out' '${{ github.sha }}')
scan_ scan-job-output-missing-red 1 < <(scan_wf '      other: x' 'bash scripts/vuln-scan.sh out' '${{ needs.build.outputs.digest }}')
# without the flag the same unscanned workflow is accepted (rule 8 is opt-in)
case_ scan-flag-off-green 0 < <(scan_wf '      other: x' 'echo skip' '${{ github.sha }}')

# rule 9: an attest step never shares a job with a `run:` build step (SLSA Build L3)
att9() { # <run line> -> one job holding the write scopes, a run step, and the attest step
cat <<EOF2
on: push
permissions:
  contents: read
jobs:
  b:
    permissions:
      id-token: write
      attestations: write
      contents: read
    steps:
      - run: $1
      - uses: actions/attest@${sha}
        with:
          subject-path: svc-bin
EOF2
}
case_ r9-go-build-with-attest-red 1 < <(att9 'go build -o svc-bin ./cmd/x')
case_ r9-make-with-attest-red 1 < <(att9 'make build')
case_ r9-docker-build-with-attest-red 1 < <(att9 'docker build -t x .')
case_ r9-script-run-with-attest-red 1 < <(att9 'bash scripts/verify-attestation.sh svc-bin --repo o/r')
case_ r9-scan-run-with-attest-red 1 < <(att9 'bash scripts/vuln-scan.sh out')
case_ r9-curl-with-attest-red 1 < <(att9 'curl -sSfL https://example.invalid/x -o x')
case_ r9-make-target-with-idtoken-red 1 < <(att9 'make verify')
case_ r9-inline-digest-check-with-attest-green 0 < <(att9 '[[ "$DIGEST" =~ ^sha256:[0-9a-f]{64}$ ]] || exit 1')
case_ r9-split-jobs-green 0 <<EOF2
on: push
permissions:
  contents: read
jobs:
  build:
    steps:
      - run: go build -o svc-bin ./cmd/x
  attest:
    needs: [build]
    permissions:
      id-token: write
      attestations: write
      contents: read
    steps:
      - uses: actions/attest@${sha}
        with:
          subject-path: svc-bin
EOF2
case_ r9-block-run-build-red 1 <<EOF2
on: push
permissions:
  contents: read
jobs:
  b:
    permissions:
      id-token: write
      attestations: write
      contents: read
    steps:
      - run: |
          set -e
          CGO_ENABLED=0 go build -trimpath -o svc-bin ./cmd/x
      - uses: actions/attest-build-provenance@${sha}
        with:
          subject-path: svc-bin
EOF2
case_ r9-local-reusable-caller-green 0 <<EOF2
on: push
permissions:
  contents: read
jobs:
  docker-build:
    permissions:
      id-token: write
      attestations: write
      contents: read
    uses: ./.github/workflows/build-attest.yaml
EOF2

# local reusable workflow: accepted ONLY at job level with the exact workflows/<f>.y(a)ml shape
case_ r9-step-level-local-action-red 1 <<EOF2
on: push
permissions:
  contents: read
jobs:
  b:
    permissions:
      id-token: write
      contents: read
    steps:
      - uses: ./.github/actions/x
EOF2
case_ r9-job-level-traversal-red 1 <<EOF2
on: push
permissions:
  contents: read
jobs:
  b:
    permissions:
      id-token: write
      attestations: write
      contents: read
    uses: ./.github/workflows/../../evil.yml
EOF2
case_ r9-job-level-yml-green 0 <<EOF2
on: push
permissions:
  contents: read
jobs:
  b:
    permissions:
      id-token: write
      attestations: write
      contents: read
    uses: ./.github/workflows/build-attest.yml
EOF2

# rule 8, per build and per STEP (the scan-run and its digest binding are one step)
r8_() { # <name> <want> <scan step lines, indented 6, on stdin>
  local d="$tmp/$1"; mkdir -p "$d"
  { cat <<EOF2
on: workflow_call
permissions:
  contents: read
jobs:
  b:
    outputs:
      digest: \${{ steps.b1.outputs.digest }}
    permissions:
      id-token: write
      attestations: write
      contents: read
    steps:
      - id: b1
        uses: docker/build-push-action@${sha}
      - uses: actions/attest@${sha}
        with:
          subject-digest: \${{ steps.b1.outputs.digest }}
EOF2
  cat; } > "$d/w.yaml"
  local rc=0; bash "$gate" --require-image-scan "$d" >/dev/null 2>&1 || rc=$?
  if [[ "$rc" -ne "$2" ]]; then printf 'FAIL  %s: want rc=%s got rc=%s\n' "$1" "$2" "$rc" >&2; fails=$((fails+1)); else printf 'ok    %s\n' "$1"; fi
}
r8_ r8-same-job-scan-in-write-job-red 1 <<'EOF2'
      - run: bash scripts/vuln-scan.sh out
        env:
          VULN_SCAN_IMAGE_DIGEST: ${{ steps.b1.outputs.digest }}
EOF2
r8_ r8-separate-read-only-scan-job-green 0 <<'EOF2'
  scan:
    needs: [b]
    permissions:
      contents: read
    steps:
      - run: bash scripts/vuln-scan.sh out
        env:
          VULN_SCAN_IMAGE_DIGEST: ${{ needs.b.outputs.digest }}
EOF2
r8_ r8-scan-job-bound-to-another-digest-red 1 <<'EOF2'
  scan:
    needs: [b]
    permissions:
      contents: read
    steps:
      - run: bash scripts/vuln-scan.sh out
        env:
          VULN_SCAN_IMAGE_DIGEST: ${{ github.sha }}
EOF2
r8_ r8-reusable-build-without-scan-red 1 <<'EOF2'
      - run: echo nothing
EOF2
r8_ r8-scan-bound-to-another-step-red 1 <<'EOF2'
      - run: bash scripts/vuln-scan.sh out
        env:
          VULN_SCAN_IMAGE_DIGEST: ${{ steps.other.outputs.digest }}
EOF2
r8_ r8-scan-run-and-digest-in-different-steps-red 1 <<'EOF2'
      - run: bash scripts/vuln-scan.sh out
      - run: echo unrelated
        env:
          VULN_SCAN_IMAGE_DIGEST: ${{ steps.b1.outputs.digest }}
EOF2
r8_ r8-two-builds-one-scan-red 1 <<'EOF2'
      - id: b2
        uses: docker/build-push-action@0123456789abcdef0123456789abcdef01234567
      - uses: actions/attest@0123456789abcdef0123456789abcdef01234567
        with:
          subject-digest: ${{ steps.b2.outputs.digest }}
      - run: bash scripts/vuln-scan.sh out
        env:
          VULN_SCAN_IMAGE_DIGEST: ${{ steps.b1.outputs.digest }}
EOF2
# the scan lives in ANOTHER file than the build: not accepted (per-file rule)
d="$tmp/r8-scan-in-other-file-red"; mkdir -p "$d"
cat > "$d/build.yaml" <<EOF2
on: workflow_call
permissions:
  contents: read
jobs:
  b:
    outputs:
      digest: \${{ steps.b1.outputs.digest }}
    steps:
      - id: b1
        uses: docker/build-push-action@${sha}
EOF2
cat > "$d/ci.yaml" <<EOF2
on: push
permissions:
  contents: read
jobs:
  scan:
    steps:
      - run: bash scripts/vuln-scan.sh out
        env:
          VULN_SCAN_IMAGE_DIGEST: \${{ needs.b.outputs.digest }}
EOF2
rc=0; bash "$gate" --require-image-scan "$d" >/dev/null 2>&1 || rc=$?
if [[ "$rc" -ne 1 ]]; then printf 'FAIL  r8-scan-in-other-file-red: want rc=1 got rc=%s\n' "$rc" >&2; fails=$((fails+1)); else echo "ok    r8-scan-in-other-file-red"; fi

# rule 6, cross-job form: read-only build job, separate attesting job bound by needs.<build>.outputs.digest
r6x() { # <name> <want> <attest subject-digest value>
case_ "$1" "$2" <<EOF2
on: push
permissions:
  contents: read
jobs:
  build:
    outputs:
      digest: \${{ steps.b1.outputs.digest }}
    steps:
      - id: b1
        uses: docker/build-push-action@${sha}
  attest:
    needs: [build]
    permissions:
      id-token: write
      attestations: write
      contents: read
    steps:
      - uses: actions/attest@${sha}
        with:
          subject-digest: $3
EOF2
}
r6x r6-cross-job-attest-by-needs-green 0 '${{ needs.build.outputs.digest }}'
r6x r6-cross-job-attest-other-digest-red 1 '${{ github.sha }}'
r6x r6-cross-job-attest-other-job-red 1 '${{ needs.other.outputs.digest }}'


# rule 10: `packages: write` only on the release path (tag/release trigger, or a reusable called only by one)
pk_case() { # name want trigger-block
  local name=$1 want=$2 trig=$3
  case_ "$name" "$want" <<EOF2
$trig
permissions:
  contents: read
jobs:
  push:
    permissions:
      contents: read
      packages: write
    runs-on: ubuntu-latest
    steps:
      - uses: docker/login-action@${sha}
EOF2
}
pk_case r10-packages-write-on-tag-green 0 $'on:\n  push:\n    tags: ["v*"]'
pk_case r10-packages-write-on-release-green 0 $'on:\n  release:\n    types: [published]'
pk_case r10-packages-write-on-push-branch-red 1 $'on:\n  push:\n    branches: [main]'
pk_case r10-packages-write-on-pull-request-red 1 $'on: pull_request'
pk_case r10-packages-write-on-workflow-call-without-caller-red 1 $'on:\n  workflow_call:'
# a reusable holding it: green when ONLY a tag workflow calls it, red when ci.yaml also grants it (the regression this rule exists for)
rd="$tmp/r10-reusable"; mkdir -p "$rd"
printf 'on:\n  workflow_call:\npermissions:\n  contents: read\njobs:\n  push:\n    permissions:\n      packages: write\n    runs-on: ubuntu-latest\n    steps:\n      - uses: docker/login-action@%s\n' "$sha" > "$rd/rb.yaml"
printf 'on:\n  push:\n    tags: ["v*"]\npermissions:\n  contents: read\njobs:\n  b:\n    permissions:\n      packages: write\n    uses: ./.github/workflows/rb.yaml\n' > "$rd/release.yaml"
rc=0; bash "$gate" "$rd" >/dev/null 2>&1 || rc=$?
if [[ "$rc" -eq 0 ]]; then echo "ok    r10-reusable-called-by-tag-only-green"; else echo "FAIL  r10-reusable-called-by-tag-only-green: rc=$rc" >&2; fails=$((fails+1)); fi
printf 'on:\n  push:\n    branches: [main]\npermissions:\n  contents: read\njobs:\n  b:\n    permissions:\n      packages: write\n    uses: ./.github/workflows/rb.yaml\n' > "$rd/ci.yaml"
rc=0; bash "$gate" "$rd" >/dev/null 2>&1 || rc=$?
if [[ "$rc" -eq 1 ]]; then echo "ok    r10-ci-grants-packages-write-to-reusable-red"; else echo "FAIL  r10-ci-grants-packages-write-to-reusable-red: want rc=1 got $rc" >&2; fails=$((fails+1)); fi

[[ "$fails" -eq 0 ]] || { printf 'workflow-permissions-fitness-selftest: %d FAIL\n' "$fails" >&2; exit 1; }
echo "workflow-permissions-fitness-selftest: all cases behaved"
