#!/usr/bin/env bash
# runner-fingerprint.sh -- ONE line per shard job in the sidecar runner.tsv (beside results.tsv; never in results.tsv or cpu.tsv,
# whose strict readers fix their column counts): which machine ran this shard and how fast it is, so a shard-time model can carry
# a per-shard runner-speed covariate (notes/cycles/2026-12-14-shard-time-model.md). CAPTURE ONLY, no verdict, always exits 0.
#
# usage: EVIDENCE_RESULTS=.evidence/results.tsv [SHARD=i] bash scripts/runner-fingerprint.sh
# line (v1, 10 tab-separated columns):
#   v1 <shard> <run> <epoch> <cpu_model> <nproc> <image_version> <image_os> <cal_mib> <cal_ms>
# cal_ms = wall ms of sha256 over cal_mib MiB of /dev/zero (a fixed CPU-bound loop; RUNNER_CAL_MIB overrides the size, default 1024).
# cal_ms is 0 when no sha256 tool is found. Fields that cannot be read are "unknown" (never empty: a tab-separated reader would shift).
# Read it with scripts/cpu-ratio.py.
# provenance: candidate; ttl: 2027-02-27; pinning: true
set -uo pipefail
res=${EVIDENCE_RESULTS:-.evidence/results.tsv}
case "$res" in */*) out="${res%/*}/runner.tsv" ;; *) out=runner.tsv ;; esac # MUT:runnerfile
clean() { local v=${1//[$'\t\r\n']/ }; v=${v//  / }; [[ -n "$v" ]] && printf '%s' "$v" || printf 'unknown'; }
cpu=""
if [[ -r /proc/cpuinfo ]]; then
  cpu=$(awk -F': *' '/^model name/ { print $2; exit }' /proc/cpuinfo 2>/dev/null)
elif command -v sysctl >/dev/null 2>&1; then
  cpu=$(sysctl -n machdep.cpu.brand_string 2>/dev/null)
fi
nproc_n=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 0)
now_ms() { if [[ -n "${EPOCHREALTIME:-}" ]]; then local t=${EPOCHREALTIME/[.,]/}; echo "${t:0:13}"; else python3 -c 'import time;print(int(time.time()*1000))'; fi; }
mib=${RUNNER_CAL_MIB:-1024}; [[ "$mib" =~ ^[1-9][0-9]*$ ]] || mib=1024
sha=""; if command -v sha256sum >/dev/null 2>&1; then sha=sha256sum; elif command -v shasum >/dev/null 2>&1; then sha="shasum -a 256"; fi
cal=0
if [[ -n "$sha" ]]; then
  t0=$(now_ms)
  head -c "$((mib * 1048576))" /dev/zero | $sha >/dev/null 2>&1
  t1=$(now_ms)
  cal=$((t1 - t0)); (( cal >= 1 )) || cal=1 # MUT:calibration
fi
case "$out" in */*) mkdir -p "${out%/*}" 2>/dev/null ;; esac
printf 'v1\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
  "$(clean "${SHARD:-}")" "$(clean "${EVIDENCE_RUN_ID:-${GITHUB_RUN_ID:-}}")" "$(date +%s)" "$(clean "$cpu")" "$nproc_n" \
  "$(clean "${ImageVersion:-}")" "$(clean "${ImageOS:-}")" "$mib" "$cal" >>"$out" 2>/dev/null || true
exit 0
