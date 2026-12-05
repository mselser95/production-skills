#!/usr/bin/env bash
# ds-ui-selftest.sh -- the design-system `ui` package (prod-new/modules/design-system/packages/ui).
# The default run is hermetic: static checks only, no network, no install, no node. It proves the manifest stays inside
# the workspace rules (React is a peer, every version is `catalog:`), the tsconfig inherits the strict base and turns on only
# the JSX and DOM settings, the sources hold no raw colour / length / duration, no server-component directive, no default
# export, every component directory is complete, every test file has a provenance header, the README states what the
# package can and cannot prove, and the catalog block in the README equals the catalog lines of the monorepo root's
# pnpm-workspace.yaml.
# Needs python3 and ps (procps) in every run (the harness proofs of the hermetic section use ps).
# DS_UI_LIVE=1 (a human, or the opt-in container job that has node >=24, pnpm 10.34.3, ps (procps) and the registry) adds the live
# section: copy the package and its theme/tokens siblings plus the root's workspace file to a scratch workspace,
# `pnpm install --ignore-scripts`, typecheck + vitest, the README walk-through (the seven numbered steps of "Adding a
# component" performed with the README's own ExampleWidget; the suite fails when the README's step list and the steps the walk
# performs differ), then MUTATIONS of the package, each proven RED after its unmutated control ran GREEN the same way.
# PKG_SRC=<dir> tests another copy of the package (mutation proofs of this script). Final line:
# `<N> ok, <M> failed[, K skipped]`. Exit: 0 all ok - 1 a case failed - 2 cannot run - 3 a green SUBSET run (DS_UI_SUBSET with
# DS_UI_HARNESS_DEV=1: final line `SUBSET RUN (<pattern>): N ok, M failed — not a full run`; never a full pass, no gate may accept status 3).
set -uo pipefail

# ---- parts (batch 8, CI under 1 minute): this suite runs as three files, each <= 15 s at 1 CPU --------------------------
# ds-ui-selftest.sh is part a; ds-ui-b-selftest.sh and ds-ui-c-selftest.sh are thin wrappers that SOURCE this file. The part is
# DERIVED FROM THE INVOKED FILE NAME ($0, which no wrapper can set): this file run directly is a, a wrapper is the letter in its own
# name, any other name is refused (exit 2). No environment variable selects a part (DS_UI_PART and PART are unset here). A part owns
# whole REGIONS of this file (the static checks, the live tier, the lane-engine proofs, the content-cache proofs); every region has
# exactly one owner, and each part pins its own ok + skipped (PART_PINS) so that no case is dropped or run twice.
unset DS_UI_PART PART
REGION_LIST="static live proofs cacheA cacheB"
PART_OWNS="a:static+live b:proofs+cacheA c:cacheB"
PART_PINS="a:233 b:25 c:13" # ok + skipped per part when the live tier did not run (the skip of a missing tool is a case)
PART_ADDED=4                       # the cases of the part-identity proof (part a), not in the original suite
ORIG_TOTAL=267                     # the original suite: 266 ok + 1 skipped
shd="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ "${BASH_SOURCE[0]}" != "$0" ]]; then
  pbase=${0##*/}
  case $pbase in ds-ui-[bc]-selftest.sh) PART=${pbase#ds-ui-}; PART=${PART%%-*} ;; *) echo "ds-ui-selftest: sourced from '$0', which is not a part file (ds-ui-{b,c}-selftest.sh)" >&2; exit 2 ;; esac
  case $0 in */*) pdir=$(cd "${0%/*}" && pwd) ;; *) pdir=$(pwd) ;; esac
  [[ -f "$0" && "$pdir" = "$shd" ]] || { echo "ds-ui-selftest: part file '$0' is not beside this suite" >&2; exit 2; }
elif [[ "${BASH_SOURCE[0]##*/}" = ds-ui-selftest.sh ]]; then PART=a
else echo "ds-ui-selftest: '${BASH_SOURCE[0]##*/}' is neither the suite nor one of its part wrappers" >&2; exit 2; fi
owns() { # <region>: does the running part own it? An unknown region is a bug in this file, never a silent skip
  local r
  [[ " $REGION_LIST " == *" $1 "* ]] || { echo "ds-ui-selftest: internal: unknown region '$1'" >&2; exit 2; }
  for r in $PART_OWNS; do [[ "${r%%:*}" == "$PART" && "+${r#*:}+" == *"+$1+"* ]] && return 0; done
  return 1
}
if [[ "${1:-}" == --part-cases ]]; then # what the part-identity proof reads: the part and the regions it owns
  printf 'part=%s' "$PART"; for pg in $REGION_LIST; do ! owns "$pg" || printf ' %s' "$pg"; done; printf '\n'; exit 0
fi
parts_check() { # prints the problem, or nothing
  local g r n p labels sum=0
  labels=""; for r in $PART_OWNS; do labels+="${r%%:*}"; done
  [[ "$labels" == abc ]] || { echo "the part labels are '$labels', expected exactly a b c once each, in order"; return; }
  for g in $REGION_LIST; do
    n=0; for r in $PART_OWNS; do [[ "+${r#*:}+" == *"+$g+"* ]] && n=$((n + 1)); done
    [[ $n -eq 1 ]] || { echo "region '$g' is owned by $n parts, expected exactly 1"; return; }
  done
  for r in $PART_OWNS; do for g in $(tr + ' ' <<<"${r#*:}"); do [[ " $REGION_LIST " == *" $g "* ]] || { echo "part ${r%%:*} owns the unknown region '$g'"; return; }; done; done
  for p in b c; do [[ -f "$shd/ds-ui-$p-selftest.sh" ]] || { echo "part file ds-ui-$p-selftest.sh is missing"; return; }; done
  for r in $PART_PINS; do sum=$((sum + ${r#*:})); done
  [[ $((sum - PART_ADDED)) -eq $ORIG_TOTAL ]] || { echo "the pins sum to $sum, minus the $PART_ADDED added cases that is $((sum - PART_ADDED)), not the original $ORIG_TOTAL (a case dropped or added without the pins)"; return; }
}
pins_check() { # FAIL-only (it adds no case): this part's ok + skipped equals its pin. Not asserted when the live tier ran (its case count is the host's) or in a subset run.
  local r want=""
  [[ -z "${DS_UI_SUBSET:-}" && $live_ran -eq 0 ]] || return 0
  for r in $PART_PINS; do [[ "${r%%:*}" == "$PART" ]] && want=${r#*:}; done
  [[ $((ok + skipped)) -eq ${want:--1} ]] || fail "parts: part $PART ran $((ok + skipped)) cases (ok + skipped), its pin is ${want:-none}"
}
live_ran=0

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
root_mod="$here/prod-new/modules/monorepo-root"
ds_pkgs="$here/prod-new/modules/design-system/packages"
pkg="${PKG_SRC:-$ds_pkgs/ui}"
command -v python3 >/dev/null 2>&1 || { echo "FAIL: python3 not found" >&2; exit 2; }
command -v ps >/dev/null 2>&1 || { echo "FAIL: ps (procps) not found" >&2; exit 2; }
[[ -f "$pkg/package.json" ]] || { echo "FAIL: no package at $pkg" >&2; exit 2; }
# the live section needs node and pnpm: asked for under CI=true without them it is a FAILURE (decided here, before any work), never a silent skip
if [[ -n "${DS_UI_LIVE:-}" && "${CI:-}" == true ]] && { ! command -v node >/dev/null 2>&1 || ! command -v pnpm >/dev/null 2>&1; }; then
  echo "FAIL: DS_UI_LIVE is set under CI=true but node or pnpm is not on PATH"; echo "0 ok, 1 failed"; exit 1
fi
tmp="$(mktemp -d "${TMPDIR:-/tmp}/ds-ui.XXXXXX")" || exit 2
trap 'chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
export TMPDIR="$tmp" HOME="$tmp/home"; mkdir -p "$HOME"

# DS_UI_SUBSET=<ERE> keeps only the queued mutants whose first argument (their name) matches. It exists to iterate on THIS harness, so it is
# refused unless DS_UI_HARNESS_DEV=1 is also set; it never changes the default run (unset: every case runs).
if [[ -n "${DS_UI_SUBSET:-}" && "${DS_UI_HARNESS_DEV:-}" != 1 ]]; then echo "FAIL: DS_UI_SUBSET is for developing this harness and needs DS_UI_HARNESS_DEV=1" >&2; exit 2; fi

ok=0; bad=0; skipped=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
fail() { bad=$((bad + 1)); echo "FAIL $1${2:+ -- $2}"; }
skip() { skipped=$((skipped + 1)); echo "SKIP $1 -- $2"; }
report() { # <python output lines: "ok   x" / "FAIL x" / "SKIP x -- why">
  local l
  while IFS= read -r l; do
    case "$l" in
      "ok   "*) pass "${l#ok   }";;
      "FAIL "*) fail "${l#FAIL }";;
      "SKIP "*) l="${l#SKIP }"; skip "${l%% -- *}" "${l#* -- }";;
    esac
  done <<<"$1"
}

parts_problem="$(parts_check)"; [[ -z "$parts_problem" ]] || fail "parts: $parts_problem"
# BEGIN lane engine
# ---- lanes: the queued cases run in N lanes, each lane with its OWN copy of the package (copied once, not per case). It is plain bash, defined here
# (not inside the live section) so the engine's own proofs further down run it hermetically, on a scratch workspace, in the default run.
# A queued case is `<function> <name> <args...>`; the function runs in a subshell whose `pk` and `tmp` are the lane's, so every case written against
# "$pk" / "$tmp" (backups, the per-test-set control memo) is lane-private. node_modules/.pnpm, tokens and theme are shared and only read.
# FAIL CLOSED: every queued case must leave ONE well-formed `COUNTS ok bad skipped nred` line in its own result file ($res/<i>.cnt). The engine
# writes it after the case body returns, from the case's own counters, to a file the body never names; the counts are read from that file ONLY
# (never from the case's printed output). A case that dies first (unbound variable, SIGKILL, out of memory), a lane that dies, a missing, empty,
# doubled or malformed result: each is a FAIL harness line naming the case or the lane, counted. The end of the script is a flush barrier and
# (queued cases) == (results replayed) is asserted. Results are replayed in queue order whatever the lane timing.
queue=(); queue_names=(); queue_groups=(); queued_total=0; replayed_total=0; flushes=0; cap=""; cap_ok=0; cap_bad=0; cap_skipped=0; cap_nred=0
cache_on=0; cache_dir=""; cache_base=""; cache_hits=0; cache_ran=0; harness_bad=0; cache_controls_ok=1; cache_note=""; todo=()
lane_count() { # the CPUs this process may use (cgroup v2 cpu.max, or v1 cfs quota / period, when there is a quota), capped at 2
  local c q p f root="${LANE_CGROUP_ROOT:-/sys/fs/cgroup}"
  c="${LANE_NPROC:-$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)}"
  if read -r q p 2>/dev/null <"$root/cpu.max" && [[ "$q" =~ ^[0-9]+$ && "$p" =~ ^[0-9]+$ && "$p" -gt 0 ]]; then q=$(((q + p - 1) / p)); [[ $q -lt $c ]] && c=$q; fi
  for f in "$root/cpu" "$root/cpu,cpuacct"; do
    [[ -r "$f/cpu.cfs_quota_us" && -r "$f/cpu.cfs_period_us" ]] || continue
    read -r q <"$f/cpu.cfs_quota_us"; read -r p <"$f/cpu.cfs_period_us"
    if [[ "$q" =~ ^[0-9]+$ && "$p" =~ ^[0-9]+$ && "$p" -gt 0 ]]; then q=$(((q + p - 1) / p)); [[ $q -lt 1 ]] && q=1; [[ $q -lt $c ]] && c=$q; fi
    break
  done
  [[ $c -gt 2 ]] && c=2; [[ $c -lt 1 ]] && c=1
  echo "$c"
}
queue_job() { # <function> <name> <args...>: the name (second word) is what a subset selects on and what a harness failure names
  if [[ -n "${DS_UI_SUBSET:-}" && -z "${probe_lanes:-}" && ! "${2:-}" =~ $DS_UI_SUBSET ]]; then return 0; fi
  queue+=("$(printf '%q ' "$@")"); queue_names+=("${2:-$1}"); queued_total=$((queued_total + 1))
  if [[ "$1" == mutate_now ]]; then queue_groups+=("tests:${4:-}"); else queue_groups+=("case:${2:-$1}:$queued_total"); fi
}
shared_sig() { (cd "$ws/packages" && find tokens theme -type f -not -path '*/node_modules/*' -exec cksum {} + | sort | cksum); }
nm_sig() { # <package dir>: the names and checksums of what the package's OWN node_modules holds, two levels deep, symlinks (the shared store) not followed
  (cd "$1" 2>/dev/null && [[ -d node_modules ]] || { echo none; exit 0; }
   { find node_modules -maxdepth 2 -not -path 'node_modules/.vite*' -not -path 'node_modules/.vitest*' -not -path 'node_modules/.cache*'
     find node_modules -maxdepth 2 -type f -not -path 'node_modules/.vite*' -not -path 'node_modules/.vitest*' -not -path 'node_modules/.cache*' -exec cksum {} +; } 2>/dev/null | sort | cksum)
}
lane_ensure() { # <lane>: the lane's workspace exists (a pristine copy of the package, shared node_modules / tokens / theme)
  local l="$tmp/lane$1"
  [[ -d "$tmp/pristine-ui" ]] || cp -a "$pk" "$tmp/pristine-ui"
  [[ -d "$l/packages/ui" ]] && return 0
  mkdir -p "$l/packages" "$tmp/lanetmp$1"
  cp "$ws/package.json" "$ws/tsconfig.base.json" "$ws/pnpm-workspace.yaml" "$l/"
  ln -s "$ws/node_modules" "$l/node_modules"; ln -s "$ws/packages/tokens" "$l/packages/tokens"; ln -s "$ws/packages/theme" "$l/packages/theme"
  cp -a "$tmp/pristine-ui" "$l/packages/ui"
}
lane_run() { # <lane> <results dir> <queue indices...>: those queue entries, in the order given; a dirty tree after one is reported, then restored
  local l="$1" res="$2" i d s base nm0 lpk="$tmp/lane$1/packages/ui" ltmp="$tmp/lanetmp$1"; shift 2
  read -r base <"$res/shared.sig"; nm0="$(nm_sig "$tmp/pristine-ui")"
  for i in "$@"; do
    (in_lane=$l; pk="$lpk"; tmp="$ltmp"; ok=0; bad=0; skipped=0; nred=0
     eval "${queue[i]}"
     printf 'COUNTS %s %s %s %s\n' "$ok" "$bad" "$skipped" "$nred" >"$res/$i.cnt.part" && mv "$res/$i.cnt.part" "$res/$i.cnt") >"$res/$i.out" 2>&1
    d="$(diff -rq -x node_modules "$tmp/pristine-ui" "$lpk" 2>&1 | head -n 3 | sed "s#$tmp/##g" | tr '\n' ';')"
    if [[ -n "$d" ]]; then
      echo "harness: lane $l left its copy of the package dirty after queued case $((i + 1)) ($(head -c 60 <<<"${queue[i]}")): $d" >>"$res/$i.dirty"
      rm -rf "$lpk"; cp -a "$tmp/pristine-ui" "$lpk"
    elif [[ "$(nm_sig "$lpk")" != "$nm0" ]]; then
      echo "harness: lane $l left its own node_modules changed after queued case $((i + 1)) (${queue_names[i]})" >>"$res/$i.dirty"
      rm -rf "$lpk"; cp -a "$tmp/pristine-ui" "$lpk"
    fi
    s="$(shared_sig)"
    if [[ "$s" != "$base" ]]; then echo "harness: queued case $((i + 1)) (${queue_names[i]}) wrote into the shared tokens/theme packages (or another lane did, in this window)" >>"$res/$i.dirty"; base="$s"; fi
  done
  return 0
}
_hfail() { # <mode> <message>: a harness failure, printed (or, in capture mode, captured) and counted
  if [[ "$1" == capture ]]; then cap+="FAIL $2"$'\n'; cap_bad=$((cap_bad + 1)); else harness_bad=$((harness_bad + 1)); fail "$2"; fi
}
read_counts() { # <file>: sets c1..c4 from the file's ONE `COUNTS a b c d` line. 0 ok - 1 missing or empty - 2 not exactly one well-formed line
  local all="" re=$'^COUNTS ([0-9]+) ([0-9]+) ([0-9]+) ([0-9]+)\n$'
  [[ -f "$1" ]] || return 1
  IFS= read -r -d '' all <"$1" || :
  [[ -n "$all" ]] || return 1
  [[ "$all" =~ $re ]] || return 2
  c1=$((10#${BASH_REMATCH[1]})); c2=$((10#${BASH_REMATCH[2]})); c3=$((10#${BASH_REMATCH[3]})); c4=$((10#${BASH_REMATCH[4]}))
}
flush_jobs() { # [capture]: run the queue; print the results in queue order (or, with `capture`, leave the lines in $cap and the counts in $cap_ok/bad/skipped/nred)
  local mode="${1:-}" n=${#queue[@]} lanes="${probe_lanes:-$lane_n}" l i rc cr line nm res c1 c2 c3 c4 pids=() ckeys=() use_cache=0 lane_fail=0 nmiss
  [[ $n -gt 0 ]] || return 0
  flushes=$((flushes + 1)); res="$tmp/res.$flushes"; mkdir -p "$res"; cap=""; cap_ok=0; cap_bad=0; cap_skipped=0; cap_nred=0; shared_sig >"$res/shared.sig"
  # the content cache is read only by a real flush of the real queue (never a capture-mode probe), and only for the cases it can prove
  [[ $cache_on -eq 1 && "$mode" != capture && -z "${probe_lanes:-}" ]] && use_cache=1
  todo=()
  if [[ $use_cache -eq 1 ]]; then
    cache_lookup "$res" || { use_cache=0; cache_note="cache: lookup failed, every case ran"; }
    if [[ $use_cache -eq 1 ]]; then while IFS= read -r line; do ckeys+=("$line"); done <"$res/keys"; fi
  fi
  for ((i = 0; i < n; i++)); do [[ -e "$res/$i.hit" ]] || todo+=("$i"); done
  nmiss=${#todo[@]}
  [[ $lanes -gt $nmiss ]] && lanes=$nmiss
  assign_lanes "$lanes"
  for ((l = 0; l < lanes; l++)); do lane_ensure "$l"; done
  # shellcheck disable=SC2086
  for ((l = 0; l < lanes; l++)); do lane_run "$l" "$res" ${lane_list[l]} & pids[l]=$!; done
  for ((l = 0; l < lanes; l++)); do
    wait "${pids[l]}"; rc=$?
    [[ $rc -eq 0 ]] || { lane_fail=1; _hfail "$mode" "harness: lane $l exited with status $rc before it finished its queue"; }
  done
  for ((i = 0; i < n; i++)); do
    nm="${queue_names[i]}"
    if [[ -f "$res/$i.out" ]]; then
      while IFS= read -r line; do if [[ "$mode" == capture ]]; then cap+="$line"$'\n'; else printf '%s\n' "$line"; fi; done <"$res/$i.out"
    fi
    if [[ -f "$res/$i.dirty" ]]; then
      while IFS= read -r line; do _hfail "$mode" "$line"; done <"$res/$i.dirty"
    fi
    replayed_total=$((replayed_total + 1))
    read_counts "$res/$i.cnt"; cr=$?
    case $cr in
      0) if [[ "$mode" == capture ]]; then cap_ok=$((cap_ok + c1)); cap_bad=$((cap_bad + c2)); cap_skipped=$((cap_skipped + c3)); cap_nred=$((cap_nred + c4))
         else ok=$((ok + c1)); bad=$((bad + c2)); skipped=$((skipped + c3)); nred=$((nred + c4)); fi;;
      1) _hfail "$mode" "harness: case $((i + 1)) ($nm) produced no result: it died before finishing";;
      *) _hfail "$mode" "harness: case $((i + 1)) ($nm) produced a malformed result";;
    esac
    if [[ $use_cache -eq 1 ]]; then
      if [[ -e "$res/$i.hit" ]]; then cache_hits=$((cache_hits + 1))
      else
        cache_ran=$((cache_ran + 1))
        # a verdict is a candidate for the cache only when it is final and as expected: counted, no failure, no skip, no harness report on it or its lane
        [[ $cr -eq 0 && $c2 -eq 0 && $c3 -eq 0 && $lane_fail -eq 0 && ! -f "$res/$i.dirty" ]] && printf '%s\t%s\t%s\n' "${ckeys[i]}" "$res" "$i" >>"$tmp/cache.pending"
      fi
    fi
  done
  queue=(); queue_names=(); queue_groups=()
}
assign_lanes() { # <lanes>: sets lane_list[l] = the queue indices of $todo that lane l runs, in queue order. Cases that share a test set (the key of the control memo) go to ONE lane,
  # so that control runs once, not once per lane; the groups are placed largest first on the lane with the least load (equal loads: the lowest lane), so cases that
  # have a group of their own are placed round-robin. Which lane runs a case never changes what the case prints: results are replayed in queue order.
  local lanes="$1" k g l best n=${#todo[@]} grp found
  local gname=() gcount=() gkey=() gdone=() glane=() load=()
  lane_list=(); for ((l = 0; l < lanes; l++)); do lane_list[l]=""; load[l]=0; done
  for ((k = 0; k < n; k++)); do
    grp="${queue_groups[${todo[k]}]}"; found=-1
    for ((g = 0; g < ${#gname[@]}; g++)); do [[ "${gname[g]}" == "$grp" ]] && { found=$g; break; }; done
    if [[ $found -lt 0 ]]; then found=${#gname[@]}; gname+=("$grp"); gcount+=(0); gdone+=(0); fi
    gcount[found]=$((gcount[found] + 1)); gkey[k]=$found
  done
  for ((k = 0; k < ${#gname[@]}; k++)); do
    best=-1
    for ((g = 0; g < ${#gname[@]}; g++)); do [[ ${gdone[g]} -eq 0 && ( $best -lt 0 || ${gcount[g]} -gt ${gcount[best]} ) ]] && best=$g; done
    gdone[best]=1; l=0
    for ((g = 1; g < lanes; g++)); do [[ ${load[g]} -lt ${load[l]} ]] && l=$g; done
    glane[best]=$l; load[l]=$((load[l] + gcount[best] + 5))
  done
  for ((k = 0; k < n; k++)); do l=${glane[${gkey[k]}]}; lane_list[l]+="${todo[k]} "; done
}
# ---- the content cache. A queued case's verdict is a pure function of (a) its definition (the queue entry: function, name, file, test files, expected-RED
# pattern, every old / new text), (b) the CONTENT of everything its command can read, and (c) the harness text that runs it and the toolchain. The key is a
# digest of ALL of them, built conservatively: the WHOLE workspace tree (package, tokens, theme, the root's manifests and any lockfile; only node_modules is
# left out, because it is the install and is keyed by what it holds: the store listing, the store's own lockfile, every link target), the WHOLE text of this
# script, the node / pnpm / OS / python identity, and a few environment variables the tools read. Not a list of "relevant" files: a too-narrow key is a false green.
# Off unless DS_UI_CACHE_DIR names a directory; never read or written by a subset run or a harness-development run; entries are written only at the END of
# a run, and only for verdicts that were final and as expected (all `ok`, bad 0, skipped 0, the lane clean), one file per key, atomically.
cache_py_emit() { # the python helper, one process per call, never one per case
  cat >"$tmp/cache.py" <<'PY'
import hashlib, os, re, sys
VERSION = b"ds-ui-cache-1"
def sha(b): return hashlib.sha256(b).hexdigest()
def T(path, mode): return open(path, mode, encoding="utf-8", errors="surrogateescape", newline="")
def enc(t): return t.encode("utf-8", "surrogateescape")
def tree_digest(root):
    h = hashlib.sha256()
    for dp, dns, fns in os.walk(root, followlinks=False):
        dns[:] = sorted(d for d in dns if d != "node_modules")
        rel = os.path.relpath(dp, root)
        h.update(repr(("D", rel)).encode())
        for n in sorted(fns + [d for d in dns if os.path.islink(os.path.join(dp, d))]):
            p = os.path.join(dp, n)
            if os.path.islink(p): h.update(repr(("L", os.path.join(rel, n), os.readlink(p))).encode())
            else: h.update(repr(("F", os.path.join(rel, n), os.stat(p).st_mode & 0o111, sha(open(p, "rb").read()))).encode())
    return h.hexdigest()
def links(d, depth=2):
    out = []
    if not os.path.isdir(d): return ["absent"]
    for n in sorted(os.listdir(d)):
        p = os.path.join(d, n)
        out.append((n, os.readlink(p) if os.path.islink(p) else ""))
        if depth > 1 and n.startswith("@") and os.path.isdir(p) and not os.path.islink(p): out.append((n, links(p, 1)))
    return out
def install_id(ws):
    h = hashlib.sha256()
    pn = os.path.join(ws, "node_modules", ".pnpm")
    h.update(repr(sorted(os.listdir(pn)) if os.path.isdir(pn) else None).encode())
    lk = os.path.join(pn, "lock.yaml")
    h.update(sha(open(lk, "rb").read()).encode() if os.path.isfile(lk) else b"nolock")
    h.update(repr(links(os.path.join(ws, "node_modules"))).encode())
    pk = os.path.join(ws, "packages")
    for n in (sorted(os.listdir(pk)) if os.path.isdir(pk) else []):
        h.update(repr((n, links(os.path.join(pk, n, "node_modules")))).encode())
    return h.hexdigest()
def parse_counts(s):
    m = re.fullmatch(r"COUNTS (\d+) (\d+) (\d+) (\d+)\n", s)
    return tuple(int(x) for x in m.groups()) if m else None
def final_green(lines, c):  # a verdict that may be remembered: all ok, nothing failed or skipped, one ok line per counted ok
    return c is not None and c[1] == 0 and c[2] == 0 and len(lines) == c[0] and c[3] <= c[0] and all(l.startswith("ok   ") and "\r" not in l for l in lines)
def read_entry(path, key):
    try: data = T(path, "r").read()
    except Exception: return None
    i = data.rfind("sum ")
    if i < 1 or not data.endswith("\n") or data[i - 1] != "\n": return None
    body, tail = data[:i], data[i:]
    if tail != "sum " + sha(enc(body)) + "\n": return None
    ls = body.split("\n")[:-1]
    if len(ls) < 4 or ls[0] != VERSION.decode() or ls[1] != "key " + key or not ls[2].startswith("counts ") or not re.fullmatch(r"lines \d+", ls[3]): return None
    c = parse_counts("COUNTS " + ls[2][7:] + "\n")
    lines = ls[4:]
    if int(ls[3][6:]) != len(lines) or not final_green(lines, c): return None
    return c, lines
def main():
    cmd = sys.argv[1]
    if cmd == "base":
        ws, script, envfile = sys.argv[2:5]
        h = hashlib.sha256(VERSION)
        for part in (sha(open(script, "rb").read()), sha(open(envfile, "rb").read()), tree_digest(ws), install_id(ws)): h.update(b"\0" + part.encode())
        print(h.hexdigest())
    elif cmd == "lookup":
        cdir, res, base, entries = sys.argv[2:6]
        ents = open(entries, "rb").read().split(b"\0")[:-1]
        keys = []
        for i, e in enumerate(ents):
            key = sha(base.encode() + b"\0" + e); keys.append(key)
            r = read_entry(os.path.join(cdir, key + ".entry"), key)
            if r is None: continue
            c, lines = r
            T(os.path.join(res, "%d.out" % i), "w").write("".join(l + " [cached]\n" for l in lines))
            T(os.path.join(res, "%d.cnt" % i), "w").write("COUNTS %d %d %d %d\n" % c)
            T(os.path.join(res, "%d.hit" % i), "w").close()
        T(os.path.join(res, "keys"), "w").write("".join(k + "\n" for k in keys))
    elif cmd == "store":
        cdir, pending = sys.argv[2:4]
        os.makedirs(cdir, exist_ok=True)
        n = 0
        for row in T(pending, "r").read().splitlines():
            key, res, i = row.split("\t")
            try:
                c = parse_counts(T(os.path.join(res, i + ".cnt"), "r").read())
                lines = T(os.path.join(res, i + ".out"), "r").read().split("\n")[:-1]
            except Exception: continue
            if not final_green(lines, c): continue
            body = "".join(l + "\n" for l in [VERSION.decode(), "key " + key, "counts %d %d %d %d" % c, "lines %d" % len(lines)] + lines)
            tmpf = os.path.join(cdir, ".tmp.%d.%s" % (os.getpid(), key))
            with T(tmpf, "w") as fh:
                fh.write(body + "sum " + sha(enc(body)) + "\n"); fh.flush(); os.fsync(fh.fileno())
            os.replace(tmpf, os.path.join(cdir, key + ".entry")); n += 1
        print(n)
main()
PY
}
cache_env_id() { # the toolchain, as one text: node (version, arch, V8, ABI), pnpm, OS, python, and the variables the tools read
  printf 'node %s\n' "$(node -p 'process.version + " " + process.arch + " " + process.platform + " " + process.versions.v8 + " " + process.versions.modules' 2>&1)"
  printf 'pnpm %s\n' "$(pnpm -v 2>&1)"
  printf 'uname %s\n' "$(uname -srm 2>&1)"
  printf 'python %s\n' "$(python3 -V 2>&1)"
  if [[ -r /etc/os-release ]]; then printf 'os-release\n'; cat /etc/os-release; fi
  printf 'env NODE_OPTIONS=%s NODE_ENV=%s TZ=%s LANG=%s LC_ALL=%s\n' "${NODE_OPTIONS:-}" "${NODE_ENV:-}" "${TZ:-}" "${LANG:-}" "${LC_ALL:-}"
}
cache_init() { # <workspace> <script file> <toolchain text>: switches the cache on (only when DS_UI_CACHE_DIR is set, and never for a subset or a harness-development run)
  cache_on=0
  [[ -n "${DS_UI_CACHE_DIR:-}" ]] || return 0
  if [[ -n "${DS_UI_SUBSET:-}" || "${DS_UI_HARNESS_DEV:-}" == 1 ]]; then cache_note="cache: off (a subset or harness-development run neither reads nor writes it)"; return 0; fi
  cache_dir="$DS_UI_CACHE_DIR"; cache_py_emit; printf '%s\n' "$3" >"$tmp/cache.env"
  cache_base="$(python3 -I -B "$tmp/cache.py" base "$1" "$2" "$tmp/cache.env" 2>/dev/null)" && [[ "$cache_base" =~ ^[0-9a-f]{64}$ ]] || { cache_note="cache: off (the key could not be computed)"; return 0; }
  : >"$tmp/cache.pending"; cache_on=1
}
cache_lookup() { # <results dir>: for every queued entry, the key; a valid entry becomes the case's own result files plus a .hit marker
  local r="$1" e
  for e in "${queue[@]}"; do printf '%s\0' "$e"; done >"$r/entries"
  python3 -I -B "$tmp/cache.py" lookup "$cache_dir" "$r" "$cache_base" "$r/entries" 2>/dev/null && [[ -f "$r/keys" ]]
}
cache_finish() { # the end of the run: the summary line, and the entries of the verdicts that were final (only when the whole run had no harness failure)
  [[ $cache_on -eq 1 ]] || { [[ -n "$cache_note" ]] && echo "$cache_note"; return 0; }
  echo "cache: $cache_hits replayed from cache, $cache_ran ran"
  [[ -n "$cache_note" ]] && echo "$cache_note"
  if [[ $harness_bad -eq 0 && $cache_controls_ok -eq 1 && -s "$tmp/cache.pending" ]]; then
    python3 -I -B "$tmp/cache.py" store "$cache_dir" "$tmp/cache.pending" >/dev/null 2>&1 || echo "cache: the entries could not be written to $cache_dir (the run's result is unaffected)"
  fi
  return 0
}
engine_finish() { # the END of the script is a flush barrier and a count check: nothing queued may be dropped or lost
  if [[ ${#queue[@]} -gt 0 ]]; then harness_bad=$((harness_bad + 1)); fail "harness: ${#queue[@]} queued case(s) were still waiting at the end of the script (no flush_jobs after the last queue_job); running them now"; flush_jobs; fi
  [[ $queued_total -eq $replayed_total ]] || { harness_bad=$((harness_bad + 1)); fail "harness: $queued_total case(s) were queued but $replayed_total result(s) were replayed"; }
  [[ -n "${tmp:-}" && -e "$tmp/barrier-missing" ]] && { harness_bad=$((harness_bad + 1)); fail "harness: a serial case reached the package while mutants were queued (a flush_jobs barrier is missing)"; }
  cache_finish
  return 0
}
finish_summary() { # the final line and the exit status. A subset run is never a full pass: its own line, and status 3 even when green
  local summary="$ok ok, $bad failed"; [[ $skipped -gt 0 ]] && summary+=", $skipped skipped"
  if [[ -n "${DS_UI_SUBSET:-}" ]]; then
    echo "SUBSET RUN ($DS_UI_SUBSET): $ok ok, $bad failed — not a full run"
    [[ $bad -eq 0 ]] && return 3
    return 1
  fi
  echo "$summary${show_part:+ (part=$PART)}"
  [[ $((ok + bad)) -gt 0 ]] || return 2
  [[ $bad -eq 0 ]]
}
# END lane engine

if owns static; then
# ---- manifest: allow-list and catalog rules, read from the monorepo-root module's own definitions
py_out="$(python3 -I -B - "$pkg/package.json" "$root_mod" <<'PY'
import ast, json, re, sys
pj, root = sys.argv[1:3]
out = []
def say(ok, msg): out.append(("ok   " if ok else "FAIL ") + msg)
d = json.load(open(pj))
src = open(root + "/scripts/monorepo_check.py").read()
vals = {}
for node in ast.parse(src).body:
    if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
        vals[node.targets[0].id] = node.value
dep_fields = ast.literal_eval(vals["DEP_FIELDS"])
ws = vals["WORKSPACE_PKG_KEYS"].args[0]
allowed = set(ast.literal_eval(ws.left)) | set(dep_fields)
extra = sorted(set(d) - allowed)
say(not extra, "package.json keys are inside the workspace allow-list" + ("" if not extra else ": refused " + ",".join(extra)))
say(d.get("name") == "@ds-scope/ui", "package name is @ds-scope/ui (the scope slot literal)")
say(d.get("private") is True and d.get("type") == "module", "private, ESM")
rootpkg = json.load(open(root + "/package.json"))
say(d.get("engines") == {"node": rootpkg["engines"]["node"]}, "engines match the root's node range")
life = {"preinstall", "install", "postinstall", "prepare", "prepublish", "prepublishOnly", "preprepare", "postprepare"}
say(not (set(d.get("scripts", {})) & life), "no lifecycle script")
say(d.get("scripts") == {"test": "vitest run", "typecheck": "tsc -p tsconfig.json"}, "scripts equal the sibling packages' texts exactly (test: vitest run, typecheck: tsc -p tsconfig.json)")
say(d.get("exports") == {".": "./src/index.ts"}, "exports is exactly the one entry ./src/index.ts")
say(d.get("sideEffects") == ["**/*.css"], "sideEffects names the stylesheets only (**/*.css), so a bundler keeps the CSS imports and may drop the rest")
say("dependencies" not in d and "optionalDependencies" not in d, "no runtime dependencies: only peers and dev dependencies")
say(d.get("peerDependencies") == {"react": "catalog:", "react-dom": "catalog:"}, "react and react-dom are the peer dependencies, from the catalog (nothing else is a peer)")
dev = d.get("devDependencies", {})
say(len(dev) > 0 and all(v in ("catalog:", "workspace:*") for v in dev.values()), "every devDependency is `catalog:` or `workspace:*` (no exact or range version in the manifest)")
say(dev.get("react") == "catalog:" and dev.get("react-dom") == "catalog:", "react and react-dom are also dev dependencies (the tests render them)")
say(dev.get("@ds-scope/theme") == "workspace:*", "the theme contract is a workspace dev dependency")
say(not any(k in dev for k in ("@vitejs/plugin-react", "happy-dom", "playwright", "@vitest/browser", "@vitest/browser-playwright", "react-aria", "react-aria-components", "styled-components", "@emotion/react", "tailwindcss")), "no browser binary tool, CSS-in-JS runtime, utility framework or second DOM environment is installed")
cat = open(root + "/pnpm-workspace.yaml").read()
m = re.search(r"^catalog:\n((?:  .*\n)+)", cat, re.M)
names = {re.sub(r"[\"']", "", l.split(":")[0].strip()) for l in m.group(1).splitlines()} if m else set()
needed = set(dev) | set(d.get("peerDependencies", {}))
for n in sorted(needed):
    if dev.get(n) == "workspace:*" or d.get("peerDependencies", {}).get(n) == "workspace:*": continue
    say(n in names, ("catalog entry exists for " if n in names else "no catalog entry in monorepo-root's pnpm-workspace.yaml for ") + n)
sys.stdout.write("\n".join(out) + "\n")
PY
)" || { fail "manifest checker did not run" "$py_out"; py_out=""; }
report "$py_out"
[[ -n "$py_out" ]] || fail "manifest checker produced no output"

# ---- tsconfig: inherits the strict base; the package turns on JSX and the DOM lib and nothing else
python3 -I -B - "$pkg/tsconfig.json" "$root_mod/tsconfig.base.json" <<'PY' && pass "tsconfig extends the base, sets only jsx=react-jsx and the DOM lib, and the base is strict (strict, noUncheckedIndexedAccess, exactOptionalPropertyTypes, verbatimModuleSyntax, ...)" || fail "tsconfig strictness"
import json, sys
t = json.load(open(sys.argv[1])); b = json.load(open(sys.argv[2]))["compilerOptions"]
assert t.get("extends") == "../../tsconfig.base.json", t.get("extends")
assert t.get("compilerOptions") == {"jsx": "react-jsx", "lib": ["es2023", "dom", "dom.iterable"]}, t.get("compilerOptions")
assert set(t.get("include", [])) == {"src", "test", "vitest.config.ts"}, t.get("include")
assert not b.get("allowJs") and not b.get("checkJs"), "the base must not build JavaScript sources"
for k in ("strict", "noUncheckedIndexedAccess", "exactOptionalPropertyTypes", "noImplicitOverride", "noFallthroughCasesInSwitch", "verbatimModuleSyntax", "isolatedModules", "noImplicitReturns", "erasableSyntaxOnly", "noUncheckedSideEffectImports"):
    assert b.get(k) is True, k
PY
extra_cfg="$(find "$pkg" -maxdepth 1 -iname 'tsconfig*.json' ! -name tsconfig.json -print | head -n 1)"
[[ -z "$extra_cfg" ]] && pass "no tsconfig*.json besides tsconfig.json in the package" || fail "an extra tsconfig file in the package" "$extra_cfg"
grep -q "environment: 'jsdom'" "$pkg/vitest.config.ts" && grep -q "setupFiles" "$pkg/vitest.config.ts" && pass "vitest.config.ts selects the jsdom environment and a setup file" || fail "vitest.config.ts: jsdom environment or setupFiles not found"
for f in package.json tsconfig.json vitest.config.ts README.md src/index.ts src/css.d.ts src/internal/cx.ts src/components/Button/Button.tsx src/components/Button/Button.css src/components/Button/Button.test.tsx test/rules.ts test/css.ts test/roles.ts test/guard.test.ts test/css-contract.test.ts test/interactive.test.tsx test/readme.test.ts test/rendered.test.tsx test/rows/Button.rows.tsx test/setup.ts test/support/a11y.ts test/support/a11y.test.tsx test/support/rendered.ts src/internal/mergeRefs.ts src/internal/present.ts src/components/Input/Input.tsx src/components/Input/Input.css src/components/Input/Input.test.tsx src/components/Checkbox/Checkbox.tsx src/components/Checkbox/Checkbox.css src/components/Checkbox/Checkbox.test.tsx src/components/Switch/Switch.tsx src/components/Switch/Switch.css src/components/Switch/Switch.test.tsx test/rows/Input.rows.tsx test/rows/Checkbox.rows.tsx test/rows/Switch.rows.tsx test/support/form.ts test/fixtures/form-idioms.tsx test/form-idioms.test.tsx test/components-readme.test.ts test/readme-duty.ts test/form-types.test.tsx src/internal/name.ts src/components/IconButton/IconButton.tsx src/components/IconButton/IconButton.css src/components/IconButton/IconButton.test.tsx src/components/Badge/Badge.tsx src/components/Badge/Badge.css src/components/Badge/Badge.test.tsx src/components/Card/Card.tsx src/components/Card/Card.css src/components/Card/Card.test.tsx src/components/Callout/Callout.tsx src/components/Callout/Callout.css src/components/Callout/Callout.test.tsx test/rows/IconButton.rows.tsx test/rows/Badge.rows.tsx test/rows/Card.rows.tsx test/rows/Callout.rows.tsx test/icon-button-types.test.tsx test/batch2-css.test.ts test/batch2-readme.test.ts; do
  [[ -f "$pkg/$f" ]] && pass "required file $f exists" || fail "required file $f is missing"
done

# ---- nothing generated is shipped or tracked
junk="$(find "$pkg" \( -name node_modules -o -name dist -o -name coverage -o -name 'pnpm-lock.yaml' -o -name 'package-lock.json' -o -name 'yarn.lock' -o -name '*.tsbuildinfo' \) -print 2>/dev/null | head -n 3)"
[[ -z "$junk" ]] && pass "no node_modules / dist / coverage / lockfile / tsbuildinfo in the package" || fail "generated files in the package" "$junk"
if git -C "$here" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  tracked="$(git -C "$here" ls-files -- "$pkg" 2>/dev/null | grep -E '(^|/)(node_modules|dist|coverage)/|pnpm-lock\.yaml|package-lock\.json|yarn\.lock' | head -n 3)"
  [[ -z "$tracked" ]] && pass "git tracks no generated file or lockfile under the package" || fail "tracked generated files" "$tracked"
else skip "git tracked-file check" "not a git work tree"; fi

# ---- source text checks (a COARSE first line: the real guards are test/guard.test.ts and test/css-contract.test.ts,
# which run in the live section and in `pnpm test`). One python process per directory, never one per line.
cat > "$tmp/scan.py" <<'PY'
import os, re, sys
src = sys.argv[1]
hits = []
HEX = re.compile(r"#[0-9a-fA-F]{3,8}\b")
FN = re.compile(r"\b(?:rgb|rgba|hsl|hsla|hwb|lab|lch|oklab|oklch|color-mix)\(")
LEN = re.compile(r"(?<![\w.#])(?<!\w-)(\d*\.?\d+)(px|rem|em|ex|ch|vh|vw|vmin|vmax|pt|pc|cm|mm|in)\b")
DUR = re.compile(r"(?<![\w.#])(?<!\w-)(\d*\.?\d+)(ms|s)\b")
for dp, _, files in os.walk(src):
    for f in sorted(files):
        p = os.path.join(dp, f)
        text = open(p, encoding="utf-8").read()
        if f.endswith(".css"):
            body = re.sub(r"/\*.*?\*/", lambda m: re.sub(r"[^\n]", " ", m.group(0)), text, flags=re.S)
            body = re.sub(r"--[\w-]+", "", body)
            body = re.sub(r"\.[A-Za-z_-][\w-]*", "", body)
            for rx, what in ((HEX, "colour"), (FN, "colour function")):
                for m in rx.finditer(body): hits.append("%s: raw %s %s" % (f, what, m.group(0)))
            for m in LEN.finditer(body):
                if float(m.group(1)) != 0 and m.group(0) != "1px": hits.append("%s: raw length %s" % (f, m.group(0)))
            for m in DUR.finditer(body):
                if float(m.group(1)) != 0: hits.append("%s: raw duration %s" % (f, m.group(0)))
        elif re.search(r"\.tsx?$", f):
            for rx, what in ((r"dangerouslySetInnerHTML", "dangerouslySetInnerHTML"), (r"['\"]use (?:client|server)['\"]", "a server-component directive"), (r"export\s+default\b", "a default export"), (r"\bReact\.FC\b|\bFunctionComponent\b", "React.FC"), (r":\s*any\b|<any>|\bas\s+any\b", "any"), (r"react-server-dom", "react-server-dom"), (r"\bstyle=\{", "an inline style")):
                if re.search(rx, text): hits.append("%s: %s" % (f, what))
sys.stdout.write("\n".join(sorted(hits)) + ("\n" if hits else ""))
PY
scan() { python3 -I -B "$tmp/scan.py" "$1"; }
hits="$(scan "$pkg/src")"
[[ -z "$hits" ]] && pass "src/ holds no raw colour, length or duration, no server-component directive, default export, React.FC, any, inline style or dangerouslySetInnerHTML (text scan)" || fail "src/ text scan" "$(head -c 300 <<<"$hits")"
n_src="$(find "$pkg/src" -type f | wc -l | tr -d ' ')"
[[ "$n_src" -ge 6 ]] && pass "src/ has $n_src files (the scan reads something)" || fail "src/ has only $n_src files"
# the scan bites: each copy with one forbidden line is caught, the clean copy is not
scan_mutant() { # <name> <relative file> <line appended>
  rm -rf "$tmp/src-mut"; cp -R "$pkg/src" "$tmp/src-mut"; printf '%s\n' "$3" >> "$tmp/src-mut/$2"
  if [[ -z "$(scan "$tmp/src-mut")" ]]; then fail "scan mutant: $1 went unnoticed"; else pass "scan mutant: $1 is caught"; fi
}
cp -R "$pkg/src" "$tmp/src-ctl"
[[ -z "$(scan "$tmp/src-ctl")" ]] && pass "scan control: the unmutated copy is clean" || fail "scan control: the unmutated copy was flagged"
scan_mutant "a hex colour in the stylesheet" components/Button/Button.css '.x { color: #ffffff; }'
scan_mutant "a 12px length in the stylesheet" components/Button/Button.css '.x { padding: 12px; }'
scan_mutant "a 200ms duration in the stylesheet" components/Button/Button.css '.x { transition: opacity 200ms; }'
scan_mutant "an rgb() colour in the stylesheet" components/Button/Button.css '.x { color: rgb(0 0 0); }'
scan_mutant "a default export" components/Button/Button.tsx 'export default Button;'
scan_mutant "dangerouslySetInnerHTML" components/Button/Button.tsx 'export const x = { dangerouslySetInnerHTML: 1 };'
scan_mutant "a use client directive" components/Button/Button.tsx "'use client';"
scan_mutant "an any annotation" components/Button/Button.tsx 'export const y = (z: any) => z;'
scan_mutant "a hex colour in the Input stylesheet" components/Input/Input.css '.x { color: #cc0000; }'
scan_mutant "a 18px length in the Checkbox stylesheet" components/Checkbox/Checkbox.css '.x { inline-size: 18px; }'
scan_mutant "a 18px length in the RadioGroup stylesheet" components/RadioGroup/RadioGroup.css '.x { inline-size: 18px; }'
scan_mutant "a 150ms duration in the Switch stylesheet" components/Switch/Switch.css '.x { transition: translate 150ms; }'
scan_mutant "an inline style in the Switch component" components/Switch/Switch.tsx 'export const z = <i style={{ margin: 0 }} />;'
printf '.x { border: 1px solid transparent; margin: 0px; width: 50%%; flex: 1; transform: rotate(360deg); animation-delay: 0s; }\n' >> "$tmp/src-ctl/components/Button/Button.css"
[[ -z "$(scan "$tmp/src-ctl")" ]] && pass "scan exemptions: 0, 0px, 1px, a percentage, a unitless number, an angle and 0s are not findings" || fail "scan exemptions: an exempt value was flagged"

# ---- every test file has a provenance header on line 1
while IFS= read -r t; do
  first="$(head -n 1 "$t")"
  grep -qE '^// provenance: (candidate; ttl: [0-9]{4}-[0-9]{2}-[0-9]{2}|derived; clause: .+); subject: ' <<<"$first" && pass "${t#"$pkg"/} has a provenance header" || fail "${t#"$pkg"/} lacks a provenance header on line 1"
done < <(find "$pkg/src" "$pkg/test" -type f \( -name '*.test.ts' -o -name '*.test.tsx' \) | sort)

# ---- component directories: three files each, an export each, an accessible-name call in every test of an interactive one
cat > "$tmp/struct.py" <<'PY'
import os, re, sys
src = sys.argv[1]
root = os.path.join(src, "components")
index = open(os.path.join(src, "index.ts"), encoding="utf-8").read()
out = []
dirs = sorted(d for d in os.listdir(root) if os.path.isdir(os.path.join(root, d)))
if not dirs: out.append("no component directory")
for n in dirs:
    d = os.path.join(root, n)
    for f in (n + ".tsx", n + ".test.tsx"):
        if not os.path.isfile(os.path.join(d, f)): out.append("%s/%s is missing" % (n, f))
    if not (os.path.isfile(os.path.join(d, n + ".css")) or os.path.isfile(os.path.join(d, n + ".module.css"))): out.append("%s has no stylesheet" % n)
    if not re.search(r"export\s*\{[^}]*\b%s\b[^}]*\}\s*from\s*'\./components/%s/%s\.tsx'" % (n, n, n), index): out.append("%s is not exported from src/index.ts" % n)
    tsx = os.path.join(d, n + ".tsx")
    if os.path.isfile(tsx) and os.path.isfile(os.path.join(d, n + ".test.tsx")):
        s = open(tsx, encoding="utf-8").read()
        if re.search(r"<(button|a|input|select|textarea|summary|details|dialog)\b|\bon(Click|Change|Input|KeyDown)\b|\brole=", s):
            if "expectAccessibleName(" not in open(os.path.join(d, n + ".test.tsx"), encoding="utf-8").read(): out.append("%s is interactive and its test never calls expectAccessibleName(" % n)
for m in re.finditer(r"from\s*'\./components/(\w+)/\1\.tsx'", index):
    if not os.path.isfile(os.path.join(root, m.group(1), m.group(1) + ".test.tsx")): out.append("%s is exported without a test file" % m.group(1))
sys.stdout.write("\n".join(sorted(set(out))) + ("\n" if out else ""))
PY
struct() { python3 -I -B "$tmp/struct.py" "$1"; }
hits="$(struct "$pkg/src")"
[[ -z "$hits" ]] && pass "every component directory has Component.tsx, a stylesheet and Component.test.tsx, an export, and an expectAccessibleName( call when interactive (text scan)" || fail "component directories" "$(head -c 300 <<<"$hits")"
rm -rf "$tmp/src-mut"; cp -R "$pkg/src" "$tmp/src-mut"
mkdir -p "$tmp/src-mut/components/Ghost"; printf "import './Ghost.css';\nexport function Ghost() { return null; }\n" > "$tmp/src-mut/components/Ghost/Ghost.tsx"; : > "$tmp/src-mut/components/Ghost/Ghost.css"
printf "export { Ghost } from './components/Ghost/Ghost.tsx';\n" >> "$tmp/src-mut/index.ts"
[[ -n "$(struct "$tmp/src-mut")" ]] && pass "structure mutant: a component exported without a test file is caught (text scan)" || fail "structure mutant: a component without a test went unnoticed"
rm -rf "$tmp/src-mut"; cp -R "$pkg/src" "$tmp/src-mut"
python3 -I -B -c 'import sys; p=sys.argv[1]; s=open(p).read(); open(p,"w").write(s.replace("expectAccessibleName(","expectAccessibleNom("))' "$tmp/src-mut/components/Button/Button.test.tsx"
[[ -n "$(struct "$tmp/src-mut")" ]] && pass "structure mutant: an interactive component whose test never calls expectAccessibleName( is caught (text scan)" || fail "structure mutant: a missing accessible-name call went unnoticed"

# ---- the walk-through's example name never equals a real component directory (the live section creates it in scratch; a real
# component of that name would be overwritten there and exempted by the README test)
walk_example_name() { # <readme> -> the component name of the step-1 block of "Adding a component"
  local line re='^<!-- file: src/components/([A-Za-z0-9]+)/[^ ]+ step: 1 -->$'
  while IFS= read -r line; do [[ "$line" =~ $re ]] && { printf '%s' "${BASH_REMATCH[1]}"; return 0; }; done < "$1"
  return 1
}
walk_collision() { # <readme> <src dir> -> prints the name when it is a real component directory, else nothing
  local n; n="$(walk_example_name "$1")" || { printf '%s' "(no step-1 block)"; return; }
  [[ -d "$2/components/$n" ]] && printf '%s' "$n"
  return 0
}
wn="$(walk_example_name "$pkg/README.md")" || wn=""
if [[ -z "$wn" ]]; then fail "walk-through example name: no step-1 block found in the README"
elif [[ -z "$(walk_collision "$pkg/README.md" "$pkg/src")" ]]; then pass "walk-through example name: $wn is not a real component directory"
else fail "walk-through example name: $wn is a real component directory (the walk-through's example must be a name that is never a component)"; fi
rm -rf "$tmp/src-mut"; cp -R "$pkg/src" "$tmp/src-mut"; mkdir -p "$tmp/src-mut/components/$wn"
[[ -n "$wn" && -n "$(walk_collision "$pkg/README.md" "$tmp/src-mut")" ]] && pass "walk-through example name mutant: a real $wn directory is caught" || fail "walk-through example name mutant: a real directory named like the example went unnoticed"
rm -rf "$tmp/src-mut"

# ---- every component directory has its render rows and its README section (a text mirror of test/rendered.test.tsx and
# test/components-readme.test.ts, which run in the live section and in `pnpm test`)
cat > "$tmp/docs.py" <<'PY'
import os, re, sys
pkg = sys.argv[1]
root = os.path.join(pkg, "src", "components")
readme = open(os.path.join(pkg, "README.md"), encoding="utf-8").read()
out = []
dirs = sorted(d for d in os.listdir(root) if os.path.isdir(os.path.join(root, d)))
if not dirs: out.append("no component directory")
for n in dirs:
    if not os.path.isfile(os.path.join(pkg, "test", "rows", n + ".rows.tsx")): out.append("%s has no test/rows/%s.rows.tsx" % (n, n))
    if not re.search(r"^## %s$" % re.escape(n), readme, re.M): out.append("README.md has no '## %s' section" % n)
sys.stdout.write("\n".join(out) + ("\n" if out else ""))
PY
docs() { python3 -I -B "$tmp/docs.py" "$1"; }
hits="$(docs "$pkg")"
[[ -z "$hits" ]] && pass "every component directory (Button, Input, Checkbox, Switch, IconButton, Badge, Card, Callout ...) has test/rows/<Name>.rows.tsx and a '## <Name>' README section (text scan)" || fail "component rows or README sections" "$(head -c 300 <<<"$hits")"
rm -rf "$tmp/pkg-mut"; mkdir -p "$tmp/pkg-mut/test"; cp -R "$pkg/src" "$tmp/pkg-mut/src"; cp -R "$pkg/test/rows" "$tmp/pkg-mut/test/rows"; cp "$pkg/README.md" "$tmp/pkg-mut/README.md"
[[ -z "$(docs "$tmp/pkg-mut")" ]] && pass "docs control: the copy placed the same way is clean" || fail "docs control: the unmutated copy was flagged"
rm -f "$tmp/pkg-mut/test/rows/Switch.rows.tsx"
[[ -n "$(docs "$tmp/pkg-mut")" ]] && pass "docs mutant: a component whose rows file is missing is caught (text scan)" || fail "docs mutant: a missing rows file went unnoticed"
cp "$pkg/test/rows/Switch.rows.tsx" "$tmp/pkg-mut/test/rows/Switch.rows.tsx"
sed 's/^## Input$/## Inpot/' "$pkg/README.md" > "$tmp/pkg-mut/README.md"
[[ -n "$(docs "$tmp/pkg-mut")" ]] && pass "docs mutant: a component with no README section is caught (text scan)" || fail "docs mutant: a missing README section went unnoticed"
rm -rf "$tmp/pkg-mut"
# the story-coverage test is the live mirror of the rows-file rule above: present, and it names the rule it enforces (a deleted or emptied test would leave the text scan alone)
sc_ok() { [[ -f "$1/test/story-coverage.test.ts" ]] && grep -q 'storyGaps' "$1/test/story-coverage.test.ts" && grep -q "the real package has no gap" "$1/test/story-coverage.test.ts"; }
sc_ok "$pkg" && pass "test/story-coverage.test.ts exists and pins 'the real package has no gap' (every component has a rows file)" || fail "test/story-coverage.test.ts is missing or no longer pins the gap rule"
rm -rf "$tmp/sc-mut"; mkdir -p "$tmp/sc-mut/test"; sed 's/the real package has no gap/x/' "$pkg/test/story-coverage.test.ts" > "$tmp/sc-mut/test/story-coverage.test.ts" 2>/dev/null
sc_ok "$tmp/sc-mut" && fail "story-coverage mutant: a renamed gap case went unnoticed" || pass "story-coverage mutant: a test that no longer pins the gap rule is caught"
rm -rf "$tmp/sc-mut"
# the live prerequisite rule, run for real: a PATH holding every tool but node and pnpm, DS_UI_LIVE set. Under CI=true that is a FAIL; outside CI it is not (the live section skips)
if [[ -z "${DS_UI_NESTED:-}" ]]; then
nb="$tmp/nonode"; mkdir -p "$nb"
IFS=: read -ra pdirs <<<"$PATH"
for d in "${pdirs[@]}"; do for f in "$d"/*; do b="${f##*/}"; case "$b" in node|pnpm|npm|npx|corepack) continue;; esac; [[ -x "$f" && ! -e "$nb/$b" ]] && ln -s "$f" "$nb/$b"; done; done
out="$(env PATH="$nb" CI=true DS_UI_LIVE=1 DS_UI_NESTED=1 PKG_SRC="$pkg" bash "${BASH_SOURCE[0]}" 2>&1)"; rc=$?
[[ $rc -eq 1 && "$out" == *"FAIL: DS_UI_LIVE is set under CI=true but node or pnpm is not on PATH"* ]] && pass "live prerequisite: no node under CI=true with DS_UI_LIVE set fails (exit 1), never a silent skip" || fail "live prerequisite: no node under CI=true (exit $rc)" "$(tail -n 2 <<<"$out" | head -c 200)"
fi

# ---- README claims that can be checked by text; the README's catalog block is the list this suite injects
py_out="$(python3 -I -B - "$pkg/README.md" "$root_mod/pnpm-workspace.yaml" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
cat = open(sys.argv[2], encoding="utf-8").read()
cm = re.search(r"^catalog:\n((?:  .*\n)+)", cat, re.M)
root_cat = {}
for l in (cm.group(1).splitlines() if cm else []):
    mm = re.fullmatch(r'  "?([^":]+)"?: (\d+\.\d+\.\d+)', l)
    if mm: root_cat[mm.group(1)] = mm.group(2)
out = []
def say(ok, msg): out.append(("ok   " if ok else "FAIL ") + msg)
m = re.search(r"<!-- catalog-block -->\n```\n([^`]*)```", text)
block = []
for l in (m.group(1).splitlines() if m else []):
    mm = re.fullmatch(r'  "?([^":]+)"?: (\d+\.\d+\.\d+)', l)
    if mm: block.append((mm.group(1), mm.group(2)))
say(len(block) >= 8 and all(root_cat.get(n) == v for n, v in block), "README's catalog block (%d lines) equals the lines of monorepo-root's pnpm-workspace.yaml for the same names" % len(block))
for name, ver in block:
    say(ver in text and name.split("/")[-1] in text, "README states %s %s" % (name, ver))
for phrase in ("layout and overflow", "real focus ring", "`:focus-visible` heuristics", "pointer versus keyboard modality", "no React Server Components", "PEER dependencies", "`0` with any unit", "visually-hidden idiom", "Adding a component", "What is tested here, and what is not", "aria-busy", "aria-disabled", "When the contract has no token for what you need", "A structural keyword the table lacks", "A breakpoint: component CSS has none", "There is NO exception", "SVG_GEOMETRY_PROPS", "COLOUR_PROPS", "declareCallbacks", "Owned attributes are found, not declared", "data-ds-probe", "Still impossible, and why", "COMPOSITE_ROLES", "aria-activedescendant", "the text guard has NO", "A private variable is not a hiding place", "import { userEvent } from '@testing-library/user-event';"):
    say(phrase in text, "README says: " + phrase)
labels = re.findall(r"<!-- (file|append|insert): (\S+) step: (\d+) -->\n```\w*\n", text)
say(len(labels) == 7, "README labels 7 blocks for the walk-through (4 files, the index line and the two README texts), each with its step")
sec = re.search(r"## Adding a component\n(.*?)\n## ", text, re.S)
steps = [int(x) for x in re.findall(r"^(\d+)\. ", sec.group(1), re.M)] if sec else []
say(steps == [1, 2, 3, 4, 5, 6, 7], "README has the numbered steps 1 to 7 in Adding a component")
say(len(re.findall(r"\*Checked by:\s[^*]+\*", sec.group(1) if sec else "")) == 7, "every numbered step ends in how it is checked")
say(sorted(int(l[2]) for l in labels) == [1, 2, 3, 4, 5, 6, 6], "the labelled blocks perform steps 1 to 6 (step 7 is the typecheck and test run)")
sys.stdout.write("\n".join(out) + "\n")
PY
)" || { fail "README checker did not run"; py_out=""; }
report "$py_out"

# ---- the repo's own brand gate, with the neutral example list (the user's real list is not in this repo): it must run and find nothing
if [[ -x "$here/_shared/probes/brand-strings.sh" || -f "$here/_shared/probes/brand-strings.sh" ]] && [[ -f "$here/_shared/brand-denylist.example.txt" ]]; then
  bs="$(bash "$here/_shared/probes/brand-strings.sh" "$pkg" --denylist "$here/_shared/brand-denylist.example.txt" 2>&1)" && pass "brand-strings.sh finds nothing in the package (example denylist; the real list is the user's)" || fail "brand-strings.sh" "$(tail -n 2 <<<"$bs" | head -c 200)"
else skip "brand-strings.sh run" "probe or example denylist not found"; fi
fi

if owns live; then
# ---- live: scratch workspace, install, typecheck, vitest, README walk-through, mutations
if [[ -z "${DS_UI_LIVE:-}" ]]; then
  skip "live section (install, typecheck, vitest, README walk-through, mutations)" "DS_UI_LIVE is not set; the default run is hermetic"
elif ! command -v node >/dev/null 2>&1 || ! command -v pnpm >/dev/null 2>&1; then
  skip "live section" "node or pnpm not found"
else
  live_ran=1
  ws="$tmp/ws"; mkdir -p "$ws/packages" "$tmp/pnpmhome"
  export PNPM_HOME="$tmp/pnpmhome" npm_config_cache="$tmp/cache" npm_config_store_dir="$tmp/store" CI=true
  # node's on-disk compile cache (keyed by file content, so never stale): every vitest start loads the same few MB of vite / jsdom / react
  export NODE_COMPILE_CACHE="$tmp/node-compile-cache"
  cp "$root_mod/package.json" "$root_mod/tsconfig.base.json" "$root_mod/pnpm-workspace.yaml" "$ws/"
  cp -R "$ds_pkgs/tokens" "$ws/packages/tokens"; cp -R "$ds_pkgs/theme" "$ws/packages/theme"; cp -R "$pkg" "$ws/packages/ui"; pk="$ws/packages/ui"
  # test/gallery-css.test.ts reads the gallery's stylesheets at ../../apps/gallery/src (the docs pages live there): the same relative place in the scratch workspace
  mkdir -p "$ws/apps/gallery"; cp -R "$ds_pkgs/../apps/gallery/src" "$ws/apps/gallery/src"
  ins="$(cd "$ws" && NODE_OPTIONS="--dns-result-order=ipv4first --no-network-family-autoselection" timeout 200 pnpm install --ignore-scripts 2>&1 | tail -n 3)"
  if [[ ! -d "$pk/node_modules" ]]; then fail "live: pnpm install" "$(tr '\n' ' ' <<<"$ins" | head -c 240)"
  else
    pass "live: pnpm install --ignore-scripts into a scratch workspace (strict catalog, minimumReleaseAge, strict peers)"
    # pm <tool> <args>: vitest and tsc start as `node <entry>` -- the pnpm wrapper costs a second node start (~0.25 s of CPU) per call and adds
    # nothing (measured: same output, same exit status); any other tool still goes through `pnpm exec`.
    pm() {
      local e=""
      case "$1" in vitest) e="node_modules/vitest/vitest.mjs";; tsc) e="node_modules/typescript/bin/tsc";; esac
      # a serial case that reaches the real package while mutants are still queued would print out of order: loud, not silent
      [[ -z "${in_lane:-}" && ${#queue[@]} -gt 0 ]] && : > "$tmp/barrier-missing"
      (cd "$pk" && if [[ -n "$e" && -f "$e" ]]; then shift; timeout 90 node "$e" "$@" 2>&1; else timeout 90 pnpm exec "$@" 2>&1; fi)
    }
    in_lane=""
    # the content cache (off unless DS_UI_CACHE_DIR is set): keyed on the workspace exactly as it is now, before any case has touched it
    cache_init "$ws" "${BASH_SOURCE[0]}" "$(cache_env_id)"
    tsc_clean=0
    out="$(pm tsc -p tsconfig.json)" && { tsc_clean=1; pass "live: typecheck (tsc -p tsconfig.json) is clean"; } || fail "live: typecheck" "$(head -c 300 <<<"$out")"
    out="$(pm vitest run)"; rc=$?
    summary_line="$(grep -E 'Tests +[0-9]+' <<<"$out" | head -n 1 | sed 's/^ *//')"
    [[ $rc -eq 0 ]] && pass "live: vitest run is green ($summary_line)" || { cache_controls_ok=0; fail "live: vitest run" "$(grep -E 'FAIL|Error' <<<"$out" | head -n 3 | head -c 300)"; }
    [[ $tsc_clean -eq 1 ]] || cache_controls_ok=0

    # the README walk-through: write the labelled blocks of a README into the package, then typecheck + the whole vitest run
    # (which runs the guards and the rendered checks over the new component). The steps the README numbers and the steps the
    # walk performs (the blocks' `step:` labels, plus 7 for the typecheck and test run) must be the same set. Restores the package.
    walk_restore() { # whatever a walk wrote (also a walk that stopped half way) goes away again
      rm -rf "$pk/src/components/ExampleWidget"; cp "$tmp/index.bak" "$pk/src/index.ts"; cp "$tmp/readme.bak" "$pk/README.md"
      [[ -e "$pk/test/rows/ExampleWidget.rows.tsx" ]] && mv -f "$pk/test/rows/ExampleWidget.rows.tsx" "$tmp/gone.ExampleWidget.rows.tsx"
      return 0
    }
    walk() { # <readme> -> 0 when green
      local readme="$1" w rc2
      cp "$pk/src/index.ts" "$tmp/index.bak"; cp "$pk/README.md" "$tmp/readme.bak"
      python3 -I -B - "$readme" "$pk" <<'PY' || { walk_out="the README's numbered steps and the steps the walk-through performs differ, or the blocks are not 7"; walk_restore; return 3; }
import os, re, sys
text = open(sys.argv[1], encoding="utf-8").read(); root = sys.argv[2]
blocks = re.findall(r"<!-- (file|append|insert): (\S+) step: (\d+) -->\n```\w*\n(.*?)```", text, re.S)
assert len(blocks) == 7, len(blocks)
sec = re.search(r"## Adding a component\n(.*?)\n## ", text, re.S)
readme_steps = {int(x) for x in re.findall(r"^(\d+)\. ", sec.group(1), re.M)} if sec else set()
performed = {int(step) for _, _, step, _ in blocks} | {7}
assert readme_steps == performed, (sorted(readme_steps), sorted(performed))
for kind, path, _, body in blocks:
    target = os.path.join(root, path)
    os.makedirs(os.path.dirname(target), exist_ok=True)
    if kind == "insert":
        # the public-surface text goes in front of the sentence that ends the paragraph
        doc = open(target, encoding="utf-8").read(); assert doc.count("No default exports.") == 1
        sentence = body.rstrip("\n"); assert sentence.endswith("."), "the inserted text is not a sentence: " + sentence
        doc = doc.replace("No default exports.", sentence + " No default exports.", 1)
        assert re.search(r"`\. " + re.escape(sentence) + r" No default exports\.", doc), "the public-surface paragraph is malformed after the insert"
        open(target, "w", encoding="utf-8").write(doc)
    elif path == "README.md":
        with open(target, "a", encoding="utf-8") as fh: fh.write("\n" + body)
    else:
        with open(target, "a" if kind == "append" else "w", encoding="utf-8") as fh: fh.write(body)
PY
      w="$(pm tsc -p tsconfig.json)"; rc2=$?
      if [[ $rc2 -eq 0 ]]; then w="$(pm vitest run)"; rc2=$?; fi
      walk_restore
      walk_out="$w"
      return $rc2
    }
    if walk "$pk/README.md"; then
      pass "live: README walk-through (the seven numbered steps of Adding a component, with ExampleWidget, including its user-event import, its render rows and its README text) is green: typecheck, vitest, the guards and the rendered checks"; walk_ok=1
    else walk_ok=0; cache_controls_ok=0; fail "live: README walk-through" "$(grep -E 'FAIL|error|differ' <<<"${walk_out:-}" | head -n 3 | head -c 300)"; fi
    [[ ! -e "$pk/src/components/ExampleWidget" && ! -e "$pk/test/rows/ExampleWidget.rows.tsx" ]] && cmp -s "$tmp/index.bak" "$pk/src/index.ts" && cmp -s "$tmp/readme.bak" "$pk/README.md" && pass "live: the walk-through left the package as it was" || fail "live: the walk-through left files behind"
    readme_mutant() { # <name> <sed script> : the README with one edit must make the walk RED (control above was GREEN)
      local name="$1"
      sed "$2" "$pk/README.md" > "$tmp/README.mut"
      if cmp -s "$pk/README.md" "$tmp/README.mut"; then fail "README mutant $name: the patch did not change the README"
      elif [[ $walk_ok -ne 1 ]]; then fail "README mutant $name: the control walk-through was not green"
      elif walk "$tmp/README.mut" >/dev/null 2>&1; then fail "README mutant $name: still GREEN (the walk-through does not bite)"
      else pass "README mutant $name: control walk-through GREEN, the mutated README is RED"; nred=$((nred + 1)); fi
    }
    nred=0
    readme_mutant "a wrong index line" 's#from '"'"'./components/ExampleWidget/ExampleWidget.tsx'"'"';#from '"'"'./components/ExampleWidget/Divid.tsx'"'"';#'
    readme_mutant "the test file block is no longer a block" 's#^<!-- file: src/components/ExampleWidget/ExampleWidget.test.tsx step: 3 -->#<!-- note: src/components/ExampleWidget/ExampleWidget.test.tsx -->#'
    readme_mutant "the render-rows block is no longer a block" 's#^<!-- file: test/rows/ExampleWidget.rows.tsx step: 4 -->#<!-- note: test/rows/ExampleWidget.rows.tsx -->#'
    readme_mutant "prose step 5 is no longer a numbered step" 's#^5\. Add the export#- Add the export#'
    readme_mutant "prose step 6 is no longer a numbered step" 's#^6\. Document it#- Document it#'
    readme_mutant "prose step 7 is no longer a numbered step" 's#^7\. Run #- Run #'
    readme_mutant "the README section block is no longer a block" 's#^<!-- append: README.md step: 6 -->#<!-- note: README.md -->#'
    readme_mutant "the public-surface text is no longer a sentence" 's#^Also `ExampleWidget` and its type `ExampleWidgetProps`\.#`ExampleWidget`, `ExampleWidgetProps`,#'
    readme_mutant "the public-surface block is no longer a block" 's#^<!-- insert: README.md step: 6 -->#<!-- note: README.md -->#'
    readme_mutant "the worked test imports user-event by default (tsc TS2339)" "s#^import { userEvent } from '@testing-library/user-event';#import userEvent from '@testing-library/user-event';#"

    # patch <file> <old> <new> [<old> <new> ...]: every old must occur exactly once (or `@all:` for every occurrence)
    patch() {
      python3 -I -B - "$@" <<'PY'
import sys
p = sys.argv[1]; rest = sys.argv[2:]
s = open(p, encoding="utf-8").read()
for old, new in zip(rest[0::2], rest[1::2]):
    if old.startswith("@all:"):
        old = old[5:]
        if s.count(old) < 1: sys.exit(3)
    elif s.count(old) != 1: sys.exit(3)
    s = s.replace(old, new)
open(p, "w", encoding="utf-8").write(s)
PY
    }
    control_ok() { # <test files>: the unmutated tree is GREEN for them (memoised per test set)
      local key c
      key="$tmp/ctl.$(printf '%s' "$1" | cksum | cut -d' ' -f1)"
      [[ -f "$key" ]] && return 0
      # shellcheck disable=SC2086
      c="$(pm vitest run $1)" || { ctl_out="$c"; return 1; }
      : > "$key"
    }
    verdict() { # <name> <mrc> <output> <regex> <control-tests>
      local name="$1" mrc="$2" m="$3" must="$4"
      if [[ $mrc -eq 0 ]]; then fail "mutant $name: still GREEN (tests do not bite)"
      elif ! grep -Eq -- "(FAIL|×).*($must)" <<<"$m"; then fail "mutant $name: RED, but not in the expected test /$must/" "$(grep -E 'FAIL|×' <<<"$m" | head -n 2 | head -c 240)"
      else pass "mutant $name: control GREEN, mutant RED in /$must/"; nred=$((nred + 1)); fi
    }
    # mutate <name> <file under the package> <test files> <failing-test regex> <old> <new> [<old> <new> ...]
    mutate_now() {
      local name="$1" file="$pk/$2" tests="$3" must="$4" m mrc; shift 4
      cp "$file" "$tmp/orig.bak"
      control_ok "$tests" || { fail "mutant $name: control (unmutated) is not green" "$(grep -E 'FAIL' <<<"${ctl_out:-}" | head -n 2 | head -c 200)"; return; }
      if ! patch "$file" "$@"; then fail "mutant $name: the patch did not apply exactly as written"; cp "$tmp/orig.bak" "$file"; return; fi
      if cmp -s "$file" "$tmp/orig.bak"; then fail "mutant $name: the patch did not change the file"; return; fi
      # shellcheck disable=SC2086
      m="$(pm vitest run $tests)"; mrc=$?
      cp "$tmp/orig.bak" "$file"
      verdict "$name" "$mrc" "$m" "$must"
    }
    # ---- lanes: the engine (lane_count, queue_job, flush_jobs, engine_finish ...) is defined near the top of this script; lane_n is read here
    lane_n="$(lane_count)"
    mutate() { queue_job mutate_now "$@"; }
    tsc_mutant_now() { # <name> <file under the package> <old> <new> : one edit must turn the typecheck RED (the clean tree's typecheck was GREEN above)
      local name="$1" file="$pk/$2" out
      [[ "${tsc_clean:-0}" -eq 1 ]] || { fail "mutant $name: control (the clean typecheck) is not green"; return; }
      cp "$file" "$tmp/tsc.bak"
      if ! patch "$file" "$3" "$4" || cmp -s "$file" "$tmp/tsc.bak"; then fail "mutant $name: the patch did not apply"
      else
        out="$(pm tsc -p tsconfig.json)" && fail "mutant $name: typecheck stayed GREEN" || { pass "mutant $name: typecheck control GREEN, mutant RED"; nred=$((nred + 1)); }
      fi
      cp "$tmp/tsc.bak" "$file"
    }
    tsc_newfile_now() { # <name> : a file with a type error is added to src/; the typecheck must turn RED
      local name="$1" out
      [[ "${tsc_clean:-0}" -eq 1 ]] || { fail "mutant $name: control (the clean typecheck) is not green"; return; }
      printf "export const bad: number = 'a';\n" > "$pk/src/zz-type-error.ts"
      out="$(pm tsc -p tsconfig.json)" && fail "mutant $name: typecheck stayed GREEN" || { pass "mutant $name: typecheck control GREEN, mutant RED"; nred=$((nred + 1)); }
      rm -f "$pk/src/zz-type-error.ts"
    }
    tsc_mutant() { queue_job tsc_mutant_now "$@"; }
    B=src/components/Button/Button.tsx; BC=src/components/Button/Button.css; BT=src/components/Button/Button.test.tsx
    G=test/guard.test.ts; CC=test/css-contract.test.ts; R=test/rendered.test.tsx; IT=test/interactive.test.tsx
    # ---- behaviour of Button
    mutate "<button> replaced by <div role=button>" $B "$BT" "renders a real" "    <button
      {...rest}" "    <div
      role=\"button\"
      {...rest}" "    </button>" "    </div>"
    mutate "default type removed" $B "$BT" "renders a real" "  type = 'button'," "  type,"
    mutate "type hard-coded to button (submit does not pass through)" $B "$BT" "passes type" "      type={type}" "      type=\"button\""
    mutate "onClick called twice per activation" $B "$BT" "fire onClick exactly once" "    onClick?.(event);" "    onClick?.(event);
    onClick?.(event);"
    mutate "disabled forced off" $B "$BT" "disabled button fires nothing" "      ref={ref}
      type={type}" "      ref={ref}
      disabled={false}
      type={type}"
    mutate "loading no longer blocks onClick" $B "$BT" "stays focusable|does not submit" "    if (loading) {" "    if (loading && false) {"
    mutate "loading no longer prevents the form submit" $B "$BT" "does not submit its form" "      event.preventDefault();
" ""
    mutate "aria-busy removed" $B "$BT" "announces aria-busy" "      aria-busy={loading ? true : rest['aria-busy']}
" ""
    mutate "loading uses native disabled instead of aria-disabled" $B "$BT" "announces aria-busy|stays focusable" "      aria-disabled={loading ? true : rest['aria-disabled']}" "      disabled={loading}"
    mutate "label hidden from assistive technology (no accessible name)" $B "$BT" "renders a real|takes the name" "<span className=\"ds-button__label\">" "<span className=\"ds-button__label\" aria-hidden=\"true\">"
    mutate "unknown props no longer reach the element" $B "$BT" "unknown and native|icon-only" "    <button
      {...rest}
" "    <button
"
    mutate "ref not forwarded" $B "$BT" "forwards ref" "      ref={ref}
" ""
    mutate "inline style written (test and guard)" $B "$BT $G" "writes no inline style|every finding in src" "      ref={ref}
" "      ref={ref}
      style={{ padding: '12px' }}
"
    mutate "class names renamed (class contract)" $B "$BT" "class contract" "\`ds-button--\${variant}\`" "\`ds-btn--\${variant}\`"
    mutate "a variant the tokens cannot express (ghost)" $B "$BT" "one variant per color.action" "['primary', 'secondary', 'destructive']" "['primary', 'secondary', 'destructive', 'ghost']"
    mutate "icons exposed to assistive technology" $B "$BT" "icons are decorative" "<span className={cx('ds-button__icon', overLeading && 'ds-button__icon--busy')} aria-hidden=\"true\">
          {leadingIcon}" "<span className={cx('ds-button__icon', overLeading && 'ds-button__icon--busy')}>
          {leadingIcon}"
    # ---- the shared test helper bites
    mutate "expectAccessibleName no longer checks anything" test/support/a11y.ts "test/support/a11y.test.tsx" "fails an icon-only|fails an empty" ".toContain(element)" ".toBeDefined()"
    # ---- guards: values and constructs
    mutate "guard: a raw hex colour in the stylesheet" $BC "$G" "no stylesheet has a finding" "  background-color: var(--ds-color-action-primary-default);
  color: var(--ds-color-text-on-action);" "  background-color: var(--ds-color-action-primary-default);
  color: #ffffff;"
    mutate "guard: a raw 12px in the stylesheet" $BC "$G" "no stylesheet has a finding" "  padding-block: var(--ds-space-inset-xs);" "  padding-block: 12px;"
    mutate "guard: a raw 200ms in the stylesheet" $BC "$G" "no stylesheet has a finding" "transition: background-color var(--ds-motion-duration-fast)" "transition: background-color 200ms"
    mutate "guard: a variable the contract does not offer" $BC "$G" "no stylesheet has a finding" "solid var(--ds-color-border-focus);" "solid var(--ds-color-border-focuss);"
    mutate "guard: a default export" $B "$G" "no TypeScript source has a finding" "export type ButtonSize = (typeof BUTTON_SIZES)[number];" "export type ButtonSize = (typeof BUTTON_SIZES)[number];
export default BUTTON_SIZES;"
    mutate "guard: dangerouslySetInnerHTML" $B "$G" "no TypeScript source has a finding" "      onClick={handleClick}
" "      onClick={handleClick}
      dangerouslySetInnerHTML={{ __html: '' }}
"
    mutate "guard: window read at module scope" $B "$G" "no TypeScript source has a finding" "export type ButtonSize = (typeof BUTTON_SIZES)[number];" "export type ButtonSize = (typeof BUTTON_SIZES)[number];
export const viewport = window.innerWidth;"
    mutate "guard: a type assertion" $B "$G" "no TypeScript source has a finding" "export type ButtonSize = (typeof BUTTON_SIZES)[number];" "export type ButtonSize = (typeof BUTTON_SIZES)[number];
export const total = BUTTON_SIZES.length as number;"
    mutate "guard: React.FC" $B "$G" "no TypeScript source has a finding" "import type { ComponentPropsWithRef, MouseEvent, ReactNode } from 'react';" "import type { ComponentPropsWithRef, FC, MouseEvent, ReactNode } from 'react';"
    mutate "guard: a use client directive" $B "$G" "no TypeScript source has a finding" "import type { ComponentPropsWithRef, MouseEvent, ReactNode } from 'react';" "'use client';
import type { ComponentPropsWithRef, MouseEvent, ReactNode } from 'react';"
    mutate "guard: the stylesheet loses its focus ring" $BC "$IT" "Button: an interactive component draws its focus ring" "  outline: var(--ds-border-width-medium) solid var(--ds-color-border-focus);" "  outline: none;"
    mutate "guard: the spinner is no longer switched off under reduced motion" $BC "$CC" "switched off under prefers-reduced-motion" "@media (prefers-reduced-motion: reduce)" "@media (prefers-contrast: more)"
    mutate "guard: a test that does not call expectAccessibleName" $BT "$IT" "calls expectAccessibleName" "@all:expectAccessibleName(" "expectAccessibleNom("
    # ---- the allow-list value grammar: each of the reviewer's silent cases, one mutant of the SHIPPED sheet or source
    mutate "guard: a named colour outside any short list (lightgray)" $BC "$G" "no stylesheet has a finding" "  cursor: not-allowed;" "  cursor: not-allowed;
  outline-color: lightgray;"
    mutate "guard: a var() fallback with a raw length" $BC "$G" "no stylesheet has a finding" "  padding-block: var(--ds-space-inset-xs);" "  padding-block: var(--ds-space-inset-xs, 1px);"
    mutate "guard: !important" $BC "$G" "no stylesheet has a finding" "  cursor: progress;" "  cursor: progress !important;"
    mutate "guard: a 1px border where the contract has border-width-thin" $BC "$G" "no stylesheet has a finding" "  border: var(--ds-border-width-thin) solid transparent;" "  border: 1px solid transparent;"
    mutate "guard: a bare z-index number" $BC "$G" "no stylesheet has a finding" "  cursor: pointer;" "  cursor: pointer;
  z-index: 5;"
    mutate "guard: a bare font-weight number" $BC "$G" "no stylesheet has a finding" "  font-weight: var(--ds-font-weight-medium);" "  font-weight: 500;"
    mutate "guard: a breakpoint literal in a media query" $BC "$G" "no stylesheet has a finding" "@media (prefers-reduced-motion: reduce) {" "@media (min-width: 40em) {
  .ds-button { margin: 0; }
}

@media (prefers-reduced-motion: reduce) {"
    mutate "guard: a named colour in an svg fill attribute (TypeScript)" $B "$G" "no TypeScript source has a finding" "<span className=\"ds-button__spinner\" aria-hidden=\"true\" />" "<svg fill=\"red\" aria-hidden=\"true\" />"
    mutate "guard: CSS text with a named colour in a template chunk (TypeScript)" $B "$G" "no TypeScript source has a finding" "\`ds-button--\${size}\`," "\`ds-button--\${size}\`, \`color: red\`,"
    mutate "guard: a hex colour in an svg fill attribute (TypeScript)" $B "$G" "no TypeScript source has a finding" "<span className=\"ds-button__spinner\" aria-hidden=\"true\" />" "<svg fill=\"#fff\" aria-hidden=\"true\" />"
    mutate "rules: the guard stops reading the fill attribute" test/rules.ts "$G" "raw-colour" "const PRESENTATIONAL = new Set(['fill', " "const PRESENTATIONAL = new Set(["
    mutate "rules: a named colour becomes a keyword" test/css.ts "$G" "no CSS named colour" "  'transparent', 'currentcolor', 'none', 'auto', 'normal'," "  'transparent', 'currentcolor', 'none', 'auto', 'normal', 'lightgray',"
    mutate "rules: z-index joins the unitless table" test/css.ts "$G" "unitless numbers allowed" "export const UNITLESS_OK: ReadonlySet<string> = new Set(['flex', " "export const UNITLESS_OK: ReadonlySet<string> = new Set(['z-index', 'flex', "
    mutate "rules: a var() fallback is no longer read" test/css.ts "$G" "raw-value #|unknown-token" "if (after?.kind === 'punct' && after.text === ',') {" "if (after?.kind === 'punct' && after.text === ',' && false) {"
    # ---- the second review: the handler walk, found-not-declared owned attributes, callbacks, colour properties, SVG, private variables
    RR=test/support/rendered.ts; RT=test/roles.ts; CSS=test/css.ts; RL=test/rules.ts
    mutate "rendered: React's props key is no longer found (the handler walk would go quiet)" $RR "$R" "React keeps its props and fiber keys" "const PROPS_PREFIX = '__reactProps\$';" "const PROPS_PREFIX = '__reactPropz\$';"
    mutate "rendered: the handler walk skips portals (reads the first container only)" $RR "$R" "bad: a dialog scrim in a portal" "const all = [...doc.body.querySelectorAll('*')];" "const all = [...(doc.body.firstElementChild?.querySelectorAll('*') ?? [])];"
    mutate "rendered: an element inside a label is exempt from the handler walk" $RR "$R" "bad: a clear icon inside a label|bad: a handler on a label itself" "    if (isInteractiveElement(el)) continue;" "    if (isInteractiveElement(el) || el.closest('label') !== null) continue;"
    mutate "rendered: key handlers are no longer handlers" $RT "$R" "bad: a key-only handler on a focusable div" "  'KeyDown', 'KeyUp', 'KeyPress',
" "  'KeyUp', 'KeyPress',
"
    mutate "rendered: a widget role needs no tabindex" $RR "$R" "bad: a role=button div with no tabindex" "role !== null && INTERACTIVE_ROLES.includes(role) && el.hasAttribute('tabindex') &&" "role !== null && INTERACTIVE_ROLES.includes(role) &&"
    mutate "rendered: the owned-attribute loop is dropped (nothing is re-rendered with the opposite)" $RR "$R" "owned attributes: a component that lets" "  for (const p of plans) {" "  for (const p of plans.slice(0, 0)) {"
    mutate "rendered: a callback in the rows file has no spy in any row" test/rows/Button.rows.tsx "$R" "lists the callbacks it passes a spy for" "['onClick', 'onMouseDown', 'onPointerDown', 'onKeyDown']" "['onClick', 'onMouseDown', 'onPointerDown', 'onKeyDown', 'onFocus']"
    RN=test/support/rendered.ts; CSSX=test/css.ts
    mutate "rendered interactivity: a tabindex of -1 counts as focusable" $RN "$IT" "anything with a tabindex of 0 or more" "  if (n !== null) return n >= 0;" "  if (n !== null) return true;"
    mutate "rendered interactivity: a disabled control counts as focusable (the focus ring walks it)" $RN "$IT" "keyboardFocusable reads the element" "  return !el.matches(':disabled') && isControl(el);" "  return isControl(el);"
    mutate "rendered interactivity: a disabled control no longer counts as interactive (a rows file of only disabled rows escapes)" $RN "$IT" "ONLY disabled rows|Ghost" "  eachElement(rows, isControl, () => (found = true));" "  eachElement(rows, keyboardFocusable, () => (found = true));"
    mutate "rendered interactivity: a rows file of only disabled controls is no finding" $RN "$IT" "ONLY disabled rows" "  return enabled ? [] : ['no enabled row" "  return true ? [] : ['no enabled row"
    mutate "rendered interactivity: contenteditable is not a control" $RN "$IT" "an editable region is|keyboardFocusable reads the element" "  return v !== null && v.trim().toLowerCase() !== 'false';" "  return false;"
    mutate "rendered interactivity: the row-content marker is honoured in a row of any component" $RN "$IT" "one control row among others" "    const container = CONTAINER_COMPONENTS.includes(row.component);
    let stop = false;" "    const container = true;
    let stop = false;"
    mutate "rendered interactivity: a marker passed as a prop to a component is not a finding" $RN "$IT" "the marker is refused where" "        if (has && !host) out.push(" "        if (has && !host && false) out.push("
    mutate "rendered interactivity: the container set gains a component" $RN "$IT" "container components, the only ones" "export const CONTAINER_COMPONENTS: readonly string[] = ['AppBar', 'Card', 'EmptyState'];" "export const CONTAINER_COMPONENTS: readonly string[] = ['AppBar', 'Card', 'EmptyState', 'Button'];"
    mutate "css: a universal :focus-visible target counts as a ring target" $CSSX "$IT" "a universal focus-visible rule is refused" "  return ringTargets(src).filter((t) => !isUniversal(t));" "  return ringTargets(src);"
    mutate "css: the :is() list is split on the whitespace inside its parentheses" $CSSX "$IT" "a universal focus-visible rule is refused" "    if (ch === '(' || ch === '[') depth += 1;" "    if (ch === '[') depth += 1;"
    mutate "css: a universal focus ring is not reported" $CSSX "$IT" "a universal focus-visible rule is refused" "isRing(d) && ringTargetsOf(d.selector).some(isUniversal)" "isRing(d) && false"
    mutate "tone rule: a stylesheet exempts itself with a tone-cue: text comment" src/components/Callout/Callout.css test/batch2-css.test.ts "only the pinned stylesheets declare tone-cue" "/* Tones map onto the contract's feedback groups" "/* tone-cue: text. Tones map onto the contract's feedback groups"
    mutate "Button: the svg is no longer sized (an unsized svg is 300 by 150 again)" $BC test/batch2-css.test.ts "an svg or an image that is a child of the slot" ".ds-button__icon > :is(svg, img) {
  flex: none;
  inline-size: var(--ds-space-inline-lg);" ".ds-button__icon > :is(svg, img) {
  flex: none;
  inline-size: auto;"
    mutate "Button: an image is no longer sized (only an svg is)" $BC test/batch2-css.test.ts "an svg or an image that is a child of the slot" "
.ds-button__icon > :is(svg, img) {" "
.ds-button__icon > svg {"
    mutate "Button: the icon slot is given a fixed size again (a text glyph is boxed)" $BC test/batch2-css.test.ts "the slot sizes itself to its content above" ".ds-button__icon {
  display: inline-flex;
  flex: none;" ".ds-button__icon {
  display: inline-flex;
  inline-size: var(--ds-space-inline-lg);
  flex: none;"
    mutate "Button: the icon slot has no minimum inline size (a text glyph is narrower than the spinner)" $BC test/batch2-css.test.ts "the slot is never smaller than the spinner" "  min-inline-size: var(--_spinner-size);" "  min-inline-size: auto;"
    mutate "Button: the spinner is sized from another token than the slot's minimum" $BC test/batch2-css.test.ts "the slot is never smaller than the spinner" "  inline-size: var(--_spinner-size);" "  inline-size: var(--ds-space-inline-lg);"
    mutate "Button: the busy slot no longer hides its icon (it shows through the spinner)" $BC test/batch2-css.test.ts "the spinner is drawn over the slot" ".ds-button__icon--busy {
  position: relative;
  visibility: hidden;" ".ds-button__icon--busy {
  position: relative;
  visibility: visible;"
    mutate "Button: the spinner in a busy slot is in flow again (the slot widens)" $BC test/batch2-css.test.ts "the spinner is drawn over the slot" ".ds-button__icon--busy > .ds-button__spinner {
  position: absolute;" ".ds-button__icon--busy > .ds-button__spinner {
  position: static;"
    mutate "Button: loading puts the spinner beside the leading icon again (the button widens)" $B "$BT" "icon only: the spinner is drawn over|a leading icon with a label" "  const overLeading = loading && has(leadingIcon);" "  const overLeading = false;"
    mutate "Button: an icon-only button with only a trailing icon gets the spinner beside it" $B "$BT" "no label and only a trailing icon" "  const overTrailing = loading && !has(children) && !has(leadingIcon) && has(trailingIcon);" "  const overTrailing = false;"
    mutate "Button: the busy class is no longer written" $B "$BT" "icon only: the spinner is drawn over" "cx('ds-button__icon', overLeading && 'ds-button__icon--busy')} aria-hidden=\"true\">
          {leadingIcon}" "cx('ds-button__icon')} aria-hidden=\"true\">
          {leadingIcon}"
    mutate "IconButton: the icon stays beside the spinner while loading (the box widens)" src/components/IconButton/IconButton.tsx src/components/IconButton/IconButton.test.tsx "the spinner replaces the icon" "leadingIcon={loading ? undefined : children}" "leadingIcon={children}"
    IGT=test/icon-glyph-name.test.tsx; A11Y=test/support/a11y.ts
    mutate "glyph: a text icon is no longer compared with the name" $A11Y "$IGT" "a text glyph the name does not contain" "name: (name) => hasWords(wordsOf(name), glyphWords)" "name: () => true"
    mutate "glyph: a symbol as text is no longer refused" $A11Y "$IGT" "a symbol as text is a finding" "  if (!/[\\p{L}\\p{N}]/u.test(glyph)) return" "  if (false) return"
    GVW=test/glyph-visible-words.test.tsx
    mutate "glyph: the name is compared by substring again (Go is in Category)" $A11Y "$GVW" "a name that merely contains the letters" "name: (name) => hasWords(wordsOf(name), glyphWords)" "name: (name) => squash(name).includes(glyph)"
    mutate "glyph: a graphic's title and description count as visible text" $A11Y "$GVW" "the title and description of a graphic are not visible text" "const NOT_TEXT = new Set(['svg', 'title', 'desc', 'script', 'style', 'template']);" "const NOT_TEXT = new Set(['script', 'style', 'template']);"
    mutate "glyph: hidden text counts as visible text" $A11Y "$GVW" "hidden text is not visible text" "  return style?.display === 'none' || style?.visibility === 'hidden';" "  return false;"
    mutate "glyph: the partial-word phrase match loses its order" $A11Y "$GVW" "a phrase must appear in order" "needle.every((w, k) => hay[i + k] === w)" "needle.every((w) => hay.includes(w))"
    RCT=test/row-content.test.tsx
    mutate "rows: a marked wrapper may hold any component (the content list is not read)" $RR "$RCT" "a pinned content component inside a marked element" " && !CONTENT_COMPONENTS.includes(nameOf(child.type))" ""
    mutate "rows: the content components gain a Ghost" $RR "$RCT" "the content components are pinned" "CONTENT_COMPONENTS: readonly string[] = ['Button'];" "CONTENT_COMPONENTS: readonly string[] = ['Button', 'Ghost'];"
    mutate "rows: the Card row's caller control is a bare native button again (54 by 21 in a browser)" test/rows/Card.rows.tsx "$RCT" "caller control is the package's own Button" "<Button variant=\"destructive\" className=\"extra\">Delete</Button>" "<button type=\"button\" className=\"extra\">Delete</button>"
    mutate "ring: the foreign-ring message no longer says the way out" $CSSX "$RCT" "a ring on a child of the component's own class is reported" "put a class on that element and target the class" "see the README"
    mutate "ring: a target that names no class of the component still counts (negation, attribute, element)" $CSSX "$IT" "a ring target must name a class" "  return focusRingTargets(src).filter((t) => isOwnedTarget(t, prefixes));" "  return focusRingTargets(src);"
    mutate "ring: a class inside :not() counts as the component's own" $CSSX "$IT" "a ring target must name a class" "  const bare = withoutNegations(target);" "  const bare = target;"
    mutate "ring: the foreign rings of a sheet are never reported" $CSSX "$IT" "no ring on another component|a ring target must name a class" "  return decls.filter((d) => isRing(d) && ringTargetsOf(d.selector).some((t) => isUniversal(t) || !isOwnedTarget(t, prefixes))).map((d) => d.selector);" "  return decls.filter((d) => false && isRing(d)).map((d) => d.selector);"
    BF=test/browser-floor.test.ts; BFT=test/browser-floor.ts
    mutate "floor: a CSS feature is added to a stylesheet and not to the table" $BC "$BF" "every property, value function" "  cursor: pointer;
  transition: background-color" "  cursor: pointer;
  container-type: inline-size;
  transition: background-color"
    mutate "floor: a README number is changed" README.md "$BF" "the README contains the computed sentence" "Computed browser floor: Chrome 88" "Computed browser floor: Chrome 87"
    mutate "floor: a required row is downgraded to an enhancement (the computed floor moves)" $BFT "$BF" "the README contains the computed sentence|an enhancement row never moves" "row(':is()', 88, 88, 78, 14, 'required'" "row(':is()', 88, 88, 78, 14, 'enhancement'"
    mutate "floor: an enhancement row is promoted to required (the computed floor moves)" $BFT "$BF" "the README contains the computed sentence" "row('accent-color', 93, 93, 92, 26.2, 'enhancement'" "row('accent-color', 93, 93, 92, 26.2, 'required'"
    mutate "floor: a universal feature is newer than the floor" $BFT "$BF" "the universal rule holds" "u('calc()', 26, 16, 7)" "u('calc()', 126, 16, 7)"
    mutate "floor: the collector no longer reads media features" $BFT "$BF" "the collector reads|every table row is used" "if (at === 'media') for" "if (false) for"
    # ---- refusal of what the collector cannot classify (nesting, media grammar, other at-rules), the floor claim, the spinner size source, Button's has()
    mutate "floor: a style rule inside a style rule is no longer recorded as nesting" $CSSX "$BF" "a style rule inside a style rule is refused" "if (stack.some((s) => !s.at)) nested.push({ kind:" "if (stack.some((s) => !s.at) && text.startsWith('@')) nested.push({ kind:"
    mutate "floor: an at-rule inside a style rule is no longer recorded as nesting" $CSSX "$BF" "an at-rule inside a style rule is refused" "if (stack.some((s) => !s.at)) nested.push({ kind:" "if (stack.some((s) => !s.at) && !text.startsWith('@')) nested.push({ kind:"
    mutate "floor: a rule inside a top-level at-rule is taken for nesting (control: that is not nesting)" $CSSX "$BF" "NOT nesting|today's stylesheets use no nesting" "stack.some((s) => !s.at)" "stack.length > 0"
    mutate "floor: the refused syntax is no longer part of the scan" $BFT "$BF" "is refused, naming the sheet|an at-rule inside a style rule is refused|nesting with an & is refused" "const refused = refusedSyntax(sheet, css);" "const refused: string[] = [];"
    mutate "floor: an & in a selector is no longer collected (the refused row cannot be used)" $BFT "$BF" "nesting with an & is refused" "if (selector.includes('&')) out.add('nesting (&)');" "if (false) out.add('nesting (&)');"
    mutate "floor: a media query with \`or\` is accepted" $CSSX "$BF" "with or is refused" "F(?: and F)*)\$" "F(?: (?:and|or) F)*)\$"
    mutate "floor: a media feature that is not (name) or (name: value) is accepted (a range)" $CSSX "$BF" "a range is refused|a range with >= is refused|a function in a value is refused" "if (f === null) bad ??=" "if (f === null && false) bad ??="
    mutate "floor: an at-rule other than @media and @keyframes (@supports) is read as a media query" $BFT "$BF" "an at-rule other than @media" "if (at !== 'media') {" "if (at !== 'media' && at !== 'supports') {"
    mutate "motion: a reduced-motion query the floor refuses is accepted as the off-switch" $CSSX "$CC" "is not an off-switch" "const f = p.ok ? p.features : [];" "const f = p.ok ? p.features : [{ name: 'prefers-reduced-motion', value: 'reduce' }];"
    mutate "motion: a conjunction with another feature is accepted as the off-switch" $CSSX "$CC" "is not an off-switch" "f.length === 1 &&" "f.length >= 1 &&"
    mutate "floor: a second, contradicting floor sentence is appended to the README" README.md "$BF" "the README states a floor exactly once" "  Computed browser floor: Chrome 88" "  The floor is Chrome 60 and Safari 12.

  Computed browser floor: Chrome 88"
    mutate "floor: a second copy of the computed sentence is no longer a finding" $BFT "$BF" "a second, contradicting floor sentence" "if (count !== 1)" "if (count < 1)"
    mutate "floor: the version-claim check reads one line at a time (a wrapped paragraph escapes)" $BFT "$BF" "a second, contradicting floor sentence" 'if (cur === null || item !== null) {' 'if (true) {'
    mutate "floor: the word none is no longer a version claim" $BFT "$BF" "a second, contradicting floor sentence" '[0-9]+)*|\bnone\b/gi;' '[0-9]+)*/gi;'
    mutate "floor: a version is again a word-bounded number (v88, M88 and 88-120 escape)" $BFT "$BF" "a second, contradicting floor sentence" 'const VERSION_WORD = /[0-9]+(?:\.[0-9]+)*|' 'const VERSION_WORD = /(?<![\w.-])\d+(?:\.\d+)*(?![\w-])|'
    mutate "floor: a nested list item opens its own block (a browser and its version part)" $BFT "$BF" "a second, contradicting floor sentence" 'if (owner !== null && indented) {' 'if (false) {'
    mutate "floor: a vendor prefix (-webkit-, -moz-) counts as a browser name" $BFT "$BF" "a second, contradicting floor sentence" '(?<![\w-])(?:chrome' '(?<![\w])(?:chrome'
    mutate "Button: a boolean or empty-string child counts as a label again" $B "$BT" "renders as nothing" "  const has = isPresent;" "  const has = (node: ReactNode): boolean => node !== undefined && node !== null;"
    mutate "spinner: only the exact selector .ds-button__spinner is read (a compound selector sizes the spinner)" $CSSX test/batch2-css.test.ts "a compound selector in" "hasClass(x, 'ds-button__spinner')" "d.selector === '.ds-button__spinner'"
    mutate "spinner: only Button.css is read" $CSSX test/batch2-css.test.ts "a compound selector in IconButton.css" "for (const sheet of sheets) {" "for (const sheet of sheets.filter((x) => x.name === 'Button.css')) {"
    mutate "spinner: --_spinner-size may be declared on any selector" $CSSX test/batch2-css.test.ts "declared only on" "&& d.selector === '.ds-button'" ""
    mutate "spinner: the slot minimum is no longer read" $CSSX test/batch2-css.test.ts "slot minimum that is not" "hasClass(x, 'ds-button__icon')" "false"
    mutate "spinner: a selector function or a compound subject is not read (startsWith on the subject)" $CSSX test/batch2-css.test.ts "selector function or a compound" "hasClass(x, 'ds-button__spinner')" "x.startsWith('.ds-button__spinner')"
    mutate "spinner (rendered): the spinner is sized from another token than the slot minimum" $BC test/spinner-rendered.test.tsx "today's stylesheets: the spinner and both slot" "  inline-size: var(--_spinner-size);" "  inline-size: var(--ds-space-inline-lg);"
    mutate "motion: a print-only reduce block is accepted as the off-switch" $CSSX "$CC" "a print-only media type is not an off-switch" "REDUCE_TYPES.has(p.ok ? p.type : null) && " ""
    mutate "motion: an enclosing at-rule around the reduce block is accepted" $CSSX "$CC" "an @media inside @supports is not an off-switch" "o.atRules.length === 1 && REDUCE.test(o.atRules[0] ?? '')" "o.atRules.some((a) => REDUCE.test(a))"
    mutate "floor: an at-rule inside an at-rule is no longer refused" $BFT "$BF" "an @media inside an @media" "if (p.atRules.length > 0 && at !== undefined) out.push(" "if (false) out.push("
    mutate "floor: @container is exempted from the at-rule refusal" $BFT "$BF" "@container is refused as an at-rule" "if (at !== 'media') {" "if (at !== 'media' && at !== 'container') {"
    mutate "floor: @scope is exempted from the at-rule refusal" $BFT "$BF" "@scope is refused as an at-rule" "if (at !== 'media') {" "if (at !== 'media' && at !== 'scope') {"
    mutate "present: an array is present whenever it is not empty" src/internal/present.ts test/present.test.tsx "an array of absent items|\\[null\\] is absent|false, \"\"" "node.some((item: ReactNode) => isPresent(item))" "node.length > 0"
    mutate "present: an empty array is present" src/internal/present.ts test/present.test.tsx "an empty array is absent" "if (Array.isArray(node)) return node.some((item: ReactNode) => isPresent(item));" "if (Array.isArray(node)) return true;"
    mutate "present: a fragment is present whatever it holds" src/internal/present.ts test/present.test.tsx "an empty fragment is absent|fragment of absent" "return isPresent(node.props.children);" "return true;"
    mutate "present: a nested array is not read recursively" src/internal/present.ts test/present.test.tsx "a nested array of absent items is absent" "node.some((item: ReactNode) => isPresent(item))" "node.some((item: ReactNode) => item !== null && item !== false && item !== '')"
    mutate "direction: a translate hidden in a custom property passes" $CSSX "$CC" "custom property" "    } else if (prop === 'transform' || prop.startsWith('--')) {" "    } else if (prop === 'transform') {"
    mutate "rendered: the container-marker finding no longer names the file" $RN "$IT" "the marker is refused where" "; a container is added to CONTAINER_COMPONENTS in test/support/rendered.ts" ""
    mutate "rules: a stroke-* property is a colour property again (prefix match)" $CSS "$G" "raw-value #" "return COLOUR_PROPS.has(prop) || BORDER_COLOUR.test(prop);" "return COLOUR_PROPS.has(prop) || BORDER_COLOUR.test(prop) || prop.startsWith('stroke');"
    mutate "rules: SVG geometry joins nothing (stroke-width: 2 is a raw number)" $CSS "$G" "raw-number #" "(UNITLESS_OK.has(prop) || SVG_GEOMETRY_PROPS.has(prop))" "UNITLESS_OK.has(prop)"
    mutate "rules: rect() is accepted on every property" $CSS "$G" "raw-value #" "name === 'rect' && prop === 'clip'" "name === 'rect'"
    mutate "rules: display and overlay leave the transition grammar" $CSS "$G" "raw-value #" "'filter', 'display', 'overlay', 'inset-inline-start', 'inset-inline-end']);" "'filter', 'inset-inline-start', 'inset-inline-end']);"
    mutate "rules: a private variable is checked against no property that reads it" $RL "$G" "raw-number #" "    for (const p of uses.get(d.prop) ?? []) {
      if (p.startsWith('--_')) continue;" "    for (const p of [] as string[]) {
      if (p.startsWith('--_')) continue;"
    mutate "rules: the 1px exemption reaches into calc()" $CSS "$G" "raw-length #" " && t.unit === 'px' && top?.math !== true)" " && t.unit === 'px')"
    mutate "rules: an expression in a paint attribute is not read (fill={RED})" $RL "$G" "raw-value #" "const literals = literalBranches(t.slice(k + 2, end));" "const literals = literalBranches(t.slice(k + 2, end)) ?? [];"
    mutate "css-contract: a transparent outline colour is not a removal" $CSS "$CC" "bad #" "width' ? /^0+(?:\\.0+)?[a-z%]*\$/.test(v) : v === 'transparent');" "width' ? /^0+(?:\\.0+)?[a-z%]*\$/.test(v) : false);"
    # ---- README: "a structural keyword the table lacks", performed on a scratch copy of the stylesheet and of KEYWORDS
    keyword_walk() {
      local css="$pk/$BC" kw="$pk/$CSS" m mrc
      control_ok "$G" || { fail "keyword walk: control (unmutated) is not green"; return; }
      cp "$css" "$tmp/k.css.bak"; cp "$kw" "$tmp/k.kw.bak"
      patch "$css" "  cursor: not-allowed;" "  cursor: not-allowed;
  display: wibble-flow;"
      m="$(pm vitest run "$G")"; mrc=$?
      verdict "keyword walk: a made-up structural keyword in a stylesheet is a finding" "$mrc" "$m" "no stylesheet has a finding"
      patch "$kw" "  'transparent', 'currentcolor', 'none', 'auto', 'normal'," "  'transparent', 'currentcolor', 'none', 'auto', 'normal', 'wibble-flow',"
      m="$(pm vitest run "$G")"; mrc=$?
      [[ $mrc -eq 0 ]] && pass "keyword walk: with the KEYWORDS entry added in the same change the stylesheet is green" || fail "keyword walk: the entry did not make it green" "$(grep -E 'FAIL|×' <<<"$m" | head -n 2 | head -c 200)"
      cp "$tmp/k.css.bak" "$css"; cp "$tmp/k.kw.bak" "$kw"
      patch "$kw" "  'transparent', 'currentcolor', 'none', 'auto', 'normal'," "  'transparent', 'currentcolor', 'none', 'auto', 'normal', 'red',"
      m="$(pm vitest run "$G")"; mrc=$?
      cp "$tmp/k.css.bak" "$css"; cp "$tmp/k.kw.bak" "$kw"
      verdict "keyword walk: a colour name added to KEYWORDS" "$mrc" "$m" "no CSS named colour"
    }
    flush_jobs
    keyword_walk
    # ---- README: "add the token first" with a new controlHeight step, performed on the scratch workspace (tokens, theme, ui)
    token_example() {
      local tk="$ws/packages/tokens" th="$ws/packages/theme" probe="$pk/src/components/Button/Probe.css" m mrc
      local dim="$tk/src/json/dimensions.json" snap="$tk/test/__snapshots__/tokens.css" con="$th/src/contract.ts"
      pt() { (cd "$1" && shift && timeout 90 pnpm exec "$@" 2>&1); }
      control_ok "$G" || { fail "token example: control (unmutated ui) is not green"; return; }
      pt "$th" vitest run >/dev/null || { fail "token example: control (theme tests) is not green"; return; }
      pt "$tk" vitest run >/dev/null || { fail "token example: control (tokens tests) is not green"; return; }
      cp "$dim" "$tmp/t.dim.bak"; cp "$snap" "$tmp/t.snap.bak"; cp "$con" "$tmp/t.con.bak"
      printf '.ds-probe {\n  block-size: var(--ds-control-height-2xl);\n}\n' > "$probe"
      m="$(pm vitest run "$G")"; mrc=$?
      verdict "token example: var(--ds-control-height-2xl) before the contract has it (unknown-token)" "$mrc" "$m" "no stylesheet has a finding"
      patch "$con" "    xl: null,
  },
  zIndex" "    xl: null,
    '2xl': null,
  },
  zIndex" || fail "token example: the contract patch did not apply"
      m="$(pt "$th" vitest run)"; mrc=$?
      if [[ $mrc -ne 0 ]] && grep -q "missing contract keys: controlHeight.2xl" <<<"$m"; then pass "token example: the contract edited alone is RED in the theme tests (control GREEN)"; nred=$((nred + 1)); else fail "token example: the contract edit alone was not RED in the theme tests" "$(head -c 200 <<<"$m")"; fi
      patch "$dim" "    \"xl\": { \"\$value\": \"3.5rem\" }
  }," "    \"xl\": { \"\$value\": \"3.5rem\" },
    \"2xl\": { \"\$value\": \"4rem\" }
  }," || fail "token example: the tokens patch did not apply"
      m="$(pt "$tk" vitest run)"; mrc=$?
      [[ $mrc -ne 0 ]] && pass "token example: a token change leaves the tokens snapshot RED until it is regenerated (step 2)" || fail "token example: the tokens snapshot stayed green after a token was added"
      pt "$tk" vitest run -u >/dev/null
      m="$(pt "$th" vitest run)"; mrc=$?
      [[ $mrc -eq 0 ]] && pass "token example: tokens + snapshot + contract: the theme tests are green" || fail "token example: the theme tests are not green after the three steps" "$(grep -E 'FAIL|Error' <<<"$m" | head -n 2 | head -c 200)"
      m="$(pt "$tk" vitest run)"; mrc=$?
      [[ $mrc -eq 0 ]] && pass "token example: the regenerated tokens snapshot is green" || fail "token example: the tokens tests are not green after the snapshot was regenerated"
      m="$(pm vitest run "$G")"; mrc=$?
      [[ $mrc -eq 0 ]] && pass "token example: the ui guard now accepts var(--ds-control-height-2xl)" || fail "token example: the ui guard still refuses the new variable" "$(grep -E 'FAIL|×' <<<"$m" | head -n 2 | head -c 200)"
      rm -f "$probe"; cp "$tmp/t.dim.bak" "$dim"; cp "$tmp/t.snap.bak" "$snap"; cp "$tmp/t.con.bak" "$con"
    }
    flush_jobs
    token_example

    # ---- the stylesheet contract, over parsed declarations
    mutate "css-contract: an outline removed with !important and no replacement" $BC "$CC" "no focus outline is removed" "  cursor: not-allowed;" "  cursor: not-allowed;
  outline: none !important"
    mutate "css-contract: the transition has no off-switch under reduced motion" $BC "$CC" "switched off under prefers-reduced-motion" "  .ds-button {
    transition: none;
  }

" ""
    mutate "css-contract: the off-switch names another selector" $BC "$CC" "switched off under prefers-reduced-motion" "  .ds-button {
    transition: none;" "  .ds-button__label {
    transition: none;"
    mutate "css-contract: a transition-property longhand with no off-switch" $BC "$CC" "switched off under prefers-reduced-motion" ".ds-button__icon {
  display: inline-flex;" ".ds-button__icon {
  transition-property: opacity;
  display: inline-flex;"
    mutate "css-contract: the outline-removal detector never detects" test/css.ts "$CC" "bad #" "const partRemoves = (part: 'style' | 'width' | 'color', v: string): boolean => (" "const partRemoves = (part: 'style' | 'width' | 'color', v: string): boolean => false && ("
    # ---- the rendered tree, over every exported component
    mutate "rendered: {...rest} after the component's own attributes (a caller overrides aria-disabled)" $B "$R $BT" "attributes the component owns" "    <button
      {...rest}
      ref={ref}" "    <button
      ref={ref}" "      onClick={handleClick}
    >" "      onClick={handleClick}
      {...rest}
    >"
    mutate "rendered: a handler on a non-interactive wrapper (onMouseDown on a div)" $B "$R" "no a11y mistake and no handler" "    <button
      {...rest}" "    <div onMouseDown={rest.onMouseDown}><button
      {...rest}" "    </button>
  );" "    </button></div>
  );"
    mutate "rendered: an image with no alt" $B "$R" "no a11y mistake and no handler" "<span className=\"ds-button__spinner\" aria-hidden=\"true\" />" "<img src=\"spin.png\" />"
    mutate "rendered: a positive tabindex" $B "$R" "no a11y mistake and no handler" "      type={type}" "      type={type}
      tabIndex={5}"
    mutate "rendered: autoFocus" $B "$R" "no a11y mistake and no handler" "      type={type}" "      type={type}
      autoFocus"
    mutate "rendered: a row names a component the index does not export" test/rows/Button.rows.tsx "$R" "has at least one row|names a component" "@all:component: 'Button'" "component: 'Buttn'"
    mutate "rendered: the click probe stops clicking" test/support/rendered.ts "$R" "bad: a clickable div|bad: a div that acts" "    await user.click(el);
" ""
    mutate "rendered: the positive-tabindex check is loosened" test/support/rendered.ts "$R" "bad: tabIndex 5" "getAttribute('tabindex')) > 0" "getAttribute('tabindex')) > 99"
    COMP=test/composite.test.tsx; IR=test/idioms-readme.test.ts; RTS=test/support/rendered.ts
    mutate "composite: a key handler on a composite container is a finding again" $RR "$COMP" "good: Escape on the element with role=dialog|good: a key handler on a tablist" "      if (composite && KEY_HANDLER_PROPS.includes(name)) continue;" "      if (false) continue;"
    mutate "composite: a click handler is allowed on a composite container (onClick joins the key handlers)" $RT "$COMP" "bad: a click handler on a dialog|the handler table" "export const KEY_HANDLER_PROPS: readonly string[] = ['onKeyDown'," "export const KEY_HANDLER_PROPS: readonly string[] = ['onClick', 'onKeyDown',"
    mutate "composite: an active-descendant container no longer frees its children from tabindex" $RR "$COMP" "good: a listbox with an active descendant" "    if (container !== null && managesFocus(container)) {" "    if (false && container !== null && managesFocus(container)) {"
    mutate "composite: every focusable composite counts as managing focus (aria-activedescendant not needed)" $RR "$COMP" "bad: an option under a focusable listbox that carries no" "  return el.hasAttribute('aria-activedescendant') || 'aria-activedescendant' in (reactProps(el) ?? {});" "  return true;"
    mutate "composite: an option under an active-descendant container needs no id" $RR "$COMP" "bad: an option with no id" "      if ((el.getAttribute('id') ?? '') === '') out.push(" "      if (false) out.push("
    mutate "composite: aria-activedescendant may name nothing" $RR "$COMP" "bad: aria-activedescendant pointing at nothing" "![...el.querySelectorAll('[id]')].some((d) => d.id === active)" "false"
    mutate "composite: a tabindex 0 container with a role that is not composite still frees its options" $RT "$COMP" "bad: an option under|good: Escape on the element" "export const COMPOSITE_ROLES: readonly string[] = ['dialog', 'alertdialog'," "export const COMPOSITE_ROLES: readonly string[] = ['alertdialog',"
    mutate "composite: focus moved into a dialog on mount is reported as an autofocus mistake" $RR "$COMP" "good: Escape on the element with role=dialog" "root.contains(active) && active.closest(DIALOG_SELECTOR) === null)" "root.contains(active))"
    mutate "composite: focus moved on mount anywhere is exempt" $RR "$COMP" "bad: focus moved on mount outside a dialog" "root.contains(active) && active.closest(DIALOG_SELECTOR) === null)" "root.contains(active) && false)"
    mutate "composite: the handler table loses its Capture forms" $RT "$COMP" "the handler table" "flatMap((b) => [\`on\${b}\`, \`on\${b}Capture\`])" "flatMap((b) => [\`on\${b}\`])"
    mutate "owned: the instance search reads the render container only (a portal is never found)" $RR "$COMP" "portal|Dialog \\(portal" "const found = instancesOf(first.baseElement, component);" "const found = instancesOf(first.container, component);"
    mutate "owned: a component that spreads rest nowhere is never reported" $RR "$COMP" "spreads rest nowhere" "if (targets.length === 0 && restLanding?.allow !== 'none')" "if (false)"
    mutate "owned: a component that spreads rest onto several elements is never reported" $RR "$COMP" "spreads rest nowhere" "if (targets.length > 1 && restLanding?.allow !== 'several')" "if (false)"
    mutate "owned: only the first element that receives the rest props is checked" $RR "$COMP" "Checkbox whose input|Dialog whose rest" "const targets = [...probe.baseElement.querySelectorAll(\`[\${PROBE}]\`)];" "const targets = [...probe.baseElement.querySelectorAll(\`[\${PROBE}]\`)].slice(0, 0);"
    mutate "owned: a reference attribute (aria-labelledby) always holds, even when the caller's value wins" $RR "$COMP" "Dialog whose rest" "REFERENCE_ATTRS.test(p.name) && now !== null && now !== opp" "REFERENCE_ATTRS.test(p.name) && now !== null"
    mutate "owned: a generated id (useId) counts as the caller winning" $RR "$COMP" "pass the checks a real component passes" "REFERENCE_ATTRS.test(p.name) && now !== null" "false && now !== null"
    mutate "owned: the overridable table of a rows file is no longer counted" test/rows/Button.rows.tsx "$R" "declared once per component" "export const overridable: Overridable = { Button: { type: 'a default of button: a caller passes submit or reset' } };" "export const overridable: Overridable = { Button: { type: 'a default of button: a caller passes submit or reset', 'aria-busy': 'free text' } };"
    mutate "owned: a row names an attribute the overridable table does not declare" test/rows/Button.rows.tsx "$R" "attributes the component owns win" "const TYPE_IS_A_DEFAULT = ['type'];" "const TYPE_IS_A_DEFAULT = ['type', 'aria-busy'];"
    mutate "css-contract: the later declaration no longer wins (first one does)" $CSS "$CC" "bad #" "if (was === undefined || d.important || !was.d.important) effective.set(part, { v, d });" "if (was === undefined) effective.set(part, { v, d });"
    mutate "css-contract: !important no longer beats a later plain declaration" $CSS "$CC" "bad #|good #" "if (was === undefined || d.important || !was.d.important) effective.set(part, { v, d });" "effective.set(part, { v, d });"
    mutate "css-contract: the first box-shadow replaces the outline even when a later one removes it" $CSS "$CC" "bad #" "if (shadow === undefined || d.important || !shadowImportant) {" "if (shadow === undefined) {"
    mutate "readme: the spread-order claim credits the text guard again" README.md "$IR" "does not credit the text guard" "the text guard has NO
   spread-order rule" "the text guard checks the
   spread order"
    # ---- the form controls: Input, Checkbox, Switch (behaviour, owned attributes, stylesheets, README, rows). Every old text is unique in its file.
    IN=src/components/Input/Input.tsx; INC=src/components/Input/Input.css; INT=src/components/Input/Input.test.tsx
    CB=src/components/Checkbox/Checkbox.tsx; CBC=src/components/Checkbox/Checkbox.css; CBT=src/components/Checkbox/Checkbox.test.tsx
    SW=src/components/Switch/Switch.tsx; SWC=src/components/Switch/Switch.css; SWT=src/components/Switch/Switch.test.tsx
    CR=test/components-readme.test.ts; FI=test/form-idioms.test.tsx
    mutate "Input: the label association is removed (no for/id)" $IN "$INT" "accessible name is its visible label|ties the label" "<label className=\"ds-input__label\" htmlFor={fieldId}>" "<label className=\"ds-input__label\">"
    mutate "Input: aria-describedby drops the error when one is shown" $IN "$INT" "describes the field by its error|hint and error together|keeps the error wired" "hasError ? errorId : undefined" "undefined"
    mutate "Input: aria-invalid is stuck on" $IN "$INT" "carries no aria-invalid" "aria-invalid={invalid || hasError ? true : undefined}" "aria-invalid={true}"
    mutate "Input: the caller's props come after the component's own attributes" $IN "$R $INT" "attributes the component owns" "      <input
        {...rest}
        ref={ref}" "      <input
        ref={ref}" "        aria-describedby={describedby === '' ? undefined : describedby}
      />" "        aria-describedby={describedby === '' ? undefined : describedby}
        {...rest}
      />"
    mutate "guard: a hard-coded colour in the Input stylesheet" $INC "$G" "no stylesheet has a finding" "  color: var(--ds-color-text-secondary);" "  color: #cc0000;"
    mutate "Checkbox: built from a non-native element (a div with role=checkbox)" $CB "$CBT" "is a native" "<input {...rest} ref={merged} className={cx('ds-checkbox__control', className)} onChange={handleChange} type=\"checkbox\" role={undefined} />" "<div role=\"checkbox\" aria-checked=\"false\" tabIndex={0} className={cx('ds-checkbox__control', className)} />"
    mutate "Checkbox: indeterminate is set as an attribute only (no DOM property)" $CB "$CBT" "is the DOM property|follows the prop both ways|a user click clears" "if (own.current !== null) own.current.indeterminate = indeterminate;" "if (own.current !== null) own.current.toggleAttribute('indeterminate', indeterminate);"
    mutate "Checkbox: the caller's ref is no longer filled" $CB "$CBT" "forwards ref" "ref={merged}" "ref={own}"
    mutate "Checkbox: the caller's props come after the component's own attributes" $CB "$R $CBT" "attributes the component owns" "<input {...rest} ref={merged} className={cx('ds-checkbox__control', className)} onChange={handleChange} type=\"checkbox\" role={undefined} />" "<input ref={merged} className={cx('ds-checkbox__control', className)} type=\"checkbox\" {...rest} />"
    mutate "guard: a hard-coded length in the Checkbox stylesheet" $CBC "$G" "no stylesheet has a finding" "  inline-size: var(--ds-space-inline-lg);" "  inline-size: 18px;"
    mutate "Switch: the switch role is removed" $SW "$SWT" "exposing the switch role" "type=\"checkbox\" role=\"switch\" aria-checked={undefined} />" "type=\"checkbox\" />"
    mutate "Switch: the state no longer follows (checked is forced off)" $SW "$SWT" "toggles by click on the label|uncontrolled: starts from defaultChecked|controlled: follows the checked prop" "type=\"checkbox\" role=\"switch\" aria-checked={undefined} />" "type=\"checkbox\" role=\"switch\" checked={false} />"
    mutate "Switch: rebuilt as a button whose aria-checked never follows the state" $SW "$SWT" "is a native checkbox input exposing" "<input {...rest} ref={ref} className={cx('ds-switch__control', className)} type=\"checkbox\" role=\"switch\" aria-checked={undefined} />" "<button type=\"button\" role=\"switch\" aria-checked=\"false\" className={cx('ds-switch__control', className)} />"
    mutate "Switch: the caller's props come after the component's own role and type" $SW "$R $SWT" "attributes the component owns" "<input {...rest} ref={ref} className={cx('ds-switch__control', className)} type=\"checkbox\" role=\"switch\" aria-checked={undefined} />" "<input ref={ref} className={cx('ds-switch__control', className)} type=\"checkbox\" role=\"switch\" {...rest} />"
    mutate "guard: a hard-coded colour in the Switch stylesheet" $SWC "$G" "no stylesheet has a finding" "  background-color: var(--ds-color-surface-page);" "  background-color: #ffffff;"
    mutate "css: the old :dir(rtl) mirror rule is put back in the Switch stylesheet" $SWC "$CC" "Switch: no :dir\\(\\) selector" ".ds-switch__control:focus-visible + .ds-switch__track {" ".ds-switch__control:checked + .ds-switch__track .ds-switch__thumb:dir(rtl) {
  inset-inline-start: calc(var(--_size) * -1);
}

.ds-switch__control:focus-visible + .ds-switch__track {"
    mutate "css: the Switch thumb moves by an x-axis translate again" $SWC "$CC" "Switch: no :dir\\(\\) selector" "  inset-inline-start: var(--_size);" "  translate: var(--_size) 0;"
    mutate "readme: a component with no README section (Switch)" README.md "$CR" "Switch: has its own section" "## Switch
" "## Swatch
"
    mutate "rendered: a row of the new component names a component the index does not export" test/rows/Switch.rows.tsx "$R" "names a component" "    component: 'Switch',
    state: 'off, with every callback a caller can pass'," "    component: 'Swtch',
    state: 'off, with every callback a caller can pass',"
    # ---- batch 2: IconButton, Badge, Card, Callout (behaviour, types, owned attributes, stylesheets, rows, README). Every old text is unique in its file.
    IB=src/components/IconButton/IconButton.tsx; IBT=src/components/IconButton/IconButton.test.tsx
    BD=src/components/Badge/Badge.tsx; BDC=src/components/Badge/Badge.css; BDT=src/components/Badge/Badge.test.tsx
    CD=src/components/Card/Card.tsx; CDT=src/components/Card/Card.test.tsx; CDH=test/card-hydration.test.tsx
    CO=src/components/Callout/Callout.tsx; COC=src/components/Callout/Callout.css; COT=src/components/Callout/Callout.test.tsx
    B2C=test/batch2-css.test.ts; B2R=test/batch2-readme.test.ts
    mutate "IconButton: the icon is exposed to assistive technology" $B "$IBT" "icon is decorative" "<span className={cx('ds-button__icon', overLeading && 'ds-button__icon--busy')} aria-hidden=\"true\">
          {leadingIcon}" "<span className={cx('ds-button__icon', overLeading && 'ds-button__icon--busy')}>
          {leadingIcon}"
    mutate "IconButton: the size class is no longer written" $IB "$IBT" "adds ds-icon-button" "\`ds-icon-button--\${size}\`" "\`ds-icon-btn--\${size}\`"
    mutate "IconButton: the size is no longer passed to Button (the height stays md)" $IB "$IBT" "adds ds-icon-button" "<Button {...rest} size={size}" "<Button {...rest}"
    mutate "Badge: the badge is made focusable" $BD "$BDT" "is not focusable|owns role, tabindex" "tabIndex: undefined" "tabIndex: 0"
    # the same edit seen by the RENDERED interactivity rule: the badge now renders a focusable span, so it is interactive and both rules apply to it
    mutate "Badge: the badge is made focusable (rendered rows: the focus-ring rule applies and is red)" $BD "$IT" "Badge: an interactive component draws its focus ring" "tabIndex: undefined" "tabIndex: 0"
    mutate "Badge: the badge is made focusable (rendered rows: the accessible-name rule applies and is red)" $BD "$IT" "the test of every interactive component calls expectAccessibleName" "tabIndex: undefined" "tabIndex: 0"
    mutate "Badge: the badge becomes a live region" $BD "$BDT" "is not a live region|owns role, tabindex" "'aria-live': undefined" "'aria-live': 'polite'"
    mutate "Badge: a caller's role is forwarded (the owned role is dropped)" $BD "$BDT" "owns role, tabindex" "{ role: undefined, " "{ "
    mutate "Card: aria-labelledby points at nothing" $CD "$CDT" "named by its heading|aria-labelledby points at the heading" "aria-labelledby={headingId}" "aria-labelledby=\"nothing\""
    mutate "Card: the heading level is hard-coded" $CD "$CDT" "writes the level the caller gives" "HEADINGS[known]" "HEADINGS[2]"
    mutate "Card: a heading with no level is dropped again (the old condition)" $CD "$CDT" "no level .* is not dropped" "  if (isPresent(heading)) {" "  if (isPresent(heading) && headingLevel !== undefined) {"
    mutate "Card: an invalid level is not caught (a level outside 1 to 6 reads the table)" $CD "$CDT" "outside 1 to 6" "return known === undefined ? 'p' : HEADINGS[known];" "return Reflect.get(HEADINGS, String(level)) ?? 'div';"
    mutate "Card: the heading id is not stable across a server render and hydration" $CD "$CDH" "ids of the server markup" "const headingId = useId();" "const headingId = \`h-\${Math.random()}\`;"
    mutate "IconButton: a trailingIcon from a spread is rendered" $IB "$IBT" "slots at run time|leadingIcon and trailingIcon that arrive" "trailingIcon={undefined} />" "/>"
    mutate "Card: a caller's aria-label wins over the heading" $CD "$CDT" "owns aria-labelledby, aria-label and role" "const OWNED = { role: undefined, 'aria-label': undefined } as const;" "const OWNED = { role: undefined } as const;"
    mutate "Callout: the default role is a live region" $CO "$COT" "has no role and is not a live region by default" "role = 'none'," "role = 'status',"
    mutate "Callout: a role outside none, status and alert passes through" $CO "$COT" "outside none, status and alert" "const live = role === 'status' || role === 'alert' ? { role } : {};" "const live = role === 'none' ? {} : { role };"
    mutate "Callout: a caller's aria-live is forwarded (the live-region attributes are not owned)" $CO "$COT" "live-region attributes are not forwarded" "{...rest} {...OWNED} ref={ref}" "{...rest} ref={ref}"
    mutate "Callout: role alert is no longer written" $CO "$COT" "polite live region" "const live = role === 'status' || role === 'alert' ? { role } : {};" "const live = role === 'status' ? { role } : {};"
    mutate "css: a padding-left in the Callout stylesheet" $COC "$CC" "Callout: only logical properties" "  padding-inline: var(--ds-space-inset-md);" "  padding-left: var(--ds-space-inset-md);"
    mutate "guard: a hard-coded colour in the Badge stylesheet" $BDC "$G" "no stylesheet has a finding" "  color: var(--ds-color-text-primary);" "  color: #cc0000;"
    mutate "css: the danger Callout reads the wrong feedback group" $COC "$B2C" "Callout: danger reads" "  background-color: var(--ds-color-feedback-negative-bg);" "  background-color: var(--ds-color-feedback-positive-bg);"
    mutate "css: two Callout tones share one border style" $COC "$B2C" "border style of its own" "  border-inline-start-style: double;" "  border-inline-start-style: solid;"
    mutate "rendered: IconButton's overridable table is no longer counted" test/rows/IconButton.rows.tsx "$R" "declared once per component" "export const overridable: Overridable = { IconButton: { type: 'a default of button, as on Button: a caller passes submit or reset' } };" "export const overridable: Overridable = { IconButton: { type: 'a default of button, as on Button: a caller passes submit or reset', 'aria-busy': 'free text' } };"
    mutate "readme: a component with no README section (Callout)" README.md "$CR" "Callout: has its own section" "## Callout
" "## Calloutx
"
    mutate "readme: the public-surface paragraph no longer names IconButtonProps" README.md "$CR" "IconButton: the public-surface paragraph names it" "\`IconButtonProps\`, \`NamedByAttribute\`" "\`NamedByAttribute\`"
    mutate "readme: IconButton has no API table (the general four-part check over every directory)" README.md "$CR" "IconButton: an API table" "| Prop | Type | Default | Notes |
|---|---|---|---|
| \`children\` | \`ReactNode\` | required |" "| \`children\` | \`ReactNode\` | required |"
    mutate "readme: the Callout section no longer says why a static callout has no role" README.md "$B2R" "Callout: says why a static callout" "announce what is inserted" "announce what is added"
    # ---- review round 2: the four README parts are checked over EVERY component directory, never from a list of names
    mutate "readme: Button's section loses its 'Not checked here' part (the reference component is not exempt)" README.md "$CR" "Button: an API table" "- **Not checked here**: a name that is empty at run time (an icon-only \`Button\`" "- Not checked here: a name that is empty at run time (an icon-only \`Button\`"
    mutate "readme: the four-part check is narrowed back to a list of names" $CR "$CR" "the check ran for every component directory" "const partsChecked = components;" "const partsChecked = ['Input', 'Checkbox', 'Switch'];"
    ghost_case() { # <1 = the section has the four parts, 0 = it has none> : a scratch component directory (not the README's example) is added with everything else in place; exit status of the README test
      local with="$1" m mrc
      cp "$pk/src/index.ts" "$tmp/gh.index.bak"; cp "$pk/README.md" "$tmp/gh.readme.bak"
      mkdir -p "$pk/src/components/Ghost"
      printf "import './Ghost.css';\nexport function Ghost() { return <hr />; }\n" > "$pk/src/components/Ghost/Ghost.tsx"
      : > "$pk/src/components/Ghost/Ghost.css"
      printf "export { Ghost } from './components/Ghost/Ghost.tsx';\nexport type { GhostProps } from './components/Ghost/Ghost.tsx';\n" >> "$pk/src/index.ts"
      python3 -I -B - "$pk/README.md" "$with" <<'PY'
import sys
p, with_parts = sys.argv[1], sys.argv[2] == "1"
doc = open(p, encoding="utf-8").read()
assert doc.count("No default exports.") == 1
doc = doc.replace("No default exports.", "Also `Ghost` and `GhostProps`. No default exports.", 1)
body = "\n## Ghost\n\nA scratch component.\n"
if with_parts: body += "\n| Prop | Type | Default | Notes |\n|---|---|---|---|\n| `className` | `string` | none | x |\n\n- **States covered**: x.\n- **Accessibility**: x.\n- **Not checked here**: x.\n"
open(p, "w", encoding="utf-8").write(doc + body)
PY
      m="$(pm vitest run "$CR")"; mrc=$?
      rm -rf "$pk/src/components/Ghost"; cp "$tmp/gh.index.bak" "$pk/src/index.ts"; cp "$tmp/gh.readme.bak" "$pk/README.md"
      ghost_out="$m"; return $mrc
    }
    flush_jobs
    if ghost_case 1; then pass "scratch component with a section of all four parts: control GREEN (index, public surface and section in place)"
    else fail "scratch component control: the README test is red with all four parts present" "$(grep -E 'FAIL|×' <<<"${ghost_out:-}" | head -n 2 | head -c 240)"; fi
    ghost_case 0; ghost_rc=$?
    verdict "a scratch component directory added without the four parts" "$ghost_rc" "${ghost_out:-}" "Ghost: an API table"
    rows_away_now() { # <Name> : the rows file of a new component is moved away and back: the rendered suite must notice (control GREEN first)
      local n="$1" m mrc
      control_ok "$R" || { fail "mutant a new component ($n) whose rows file is gone: control (unmutated) is not green"; return; }
      mv "$pk/test/rows/$n.rows.tsx" "$tmp/$n.rows.away"
      m="$(pm vitest run "$R")"; mrc=$?
      mv "$tmp/$n.rows.away" "$pk/test/rows/$n.rows.tsx"
      verdict "a new component ($n) whose rows file is gone" "$mrc" "$m" "has at least one row"
    }
    rows_away() { queue_job rows_away_now "$@"; }
    rows_away IconButton
    rows_away Callout
    flush_jobs
    # the name requirement is a type: with the nameless form allowed, the @ts-expect-error cases of test/icon-button-types.test.tsx stop being errors
    tsc_mutant "IconButton name requirement removed (the nameless case compiles)" src/internal/name.ts "export type NamedByAttribute<L extends string = string> = { 'aria-label': NonEmptyLabel<L> } | { 'aria-labelledby': NonEmptyLabel<L> };" "export type NamedByAttribute<L extends string = string> = { 'aria-label': NonEmptyLabel<L> } | { 'aria-labelledby': NonEmptyLabel<L> } | Record<never, never>;"
    # the shared Named typing (an independent review of Link): the type tests of Link, IconButton, Checkbox, Switch and Radio go RED when the children branch admits
    # null / undefined / booleans, when the empty label literal is admitted, or when the nameless form is admitted
    nm_ts_mutant() { # <name> <old> <new> : one edit of name.ts must turn the typecheck RED
      tsc_mutant "Named $1" src/internal/name.ts "$2" "$3"
    }
    nm_ts_mutant "children admit null, undefined and booleans (a Link with an optional title compiles)" "export type NameContent = Exclude<ReactNode, null | undefined | boolean>;" "export type NameContent = ReactNode;"
    nm_ts_mutant "the empty label literal is admitted (aria-label empty string compiles)" "export type NonEmptyLabel<L extends string> = L extends '' ? never : L;" "export type NonEmptyLabel<L extends string> = L;"
    nm_ts_mutant "the nameless form is admitted (Named with a bare member)" "export type Named<L extends string = string> = { children: NameContent } |" "export type Named<L extends string = string> = Record<never, never> | { children: NameContent } |"
    # the run time half (finding 1b): the report of a control with no usable name, one edit of name.ts at a time, seen by the tests of every component that uses it
    NMT="src/components/Link/Link.test.tsx src/components/Checkbox/Checkbox.test.tsx src/components/Switch/Switch.test.tsx src/components/IconButton/IconButton.test.tsx src/components/RadioGroup/RadioGroup.test.tsx"
    mutate "Named: a control with no name is never reported" src/internal/name.ts "$NMT" "reports once with console.error naming" "    if (named || reported.current || isProduction()) return;" "    return;"
    mutate "Named: the report is also written in production" src/internal/name.ts "$NMT" "is silent in production" "    if (named || reported.current || isProduction()) return;" "    if (named || reported.current) return;"
    mutate "Named: a named control is reported too" src/internal/name.ts "$NMT" "a named (control|link) reports nothing" "    if (named || reported.current || isProduction()) return;" "    if (reported.current || isProduction()) return;"
    mutate "Named: a blank aria-label counts as a name" src/internal/name.ts "$NMT" "empty or blank aria-label" "typeof text === 'string' && text.trim() !== ''" "typeof text === 'string' && text !== ''"
    mutate "Named: a blank text child counts as a name" src/internal/name.ts "$NMT" "empty or blank aria-label" "  if (typeof node === 'string') return node.trim() !== '';" "  if (typeof node === 'string') return node !== '';"
    mutate "Named: the once flag is never kept (StrictMode reports twice; the Link test catches it)" src/internal/name.ts "$NMT" "reports once under StrictMode too" "    reported.current = true;" "    reported.current = false;"
    mutate "Named: the report does not name the component" src/internal/name.ts "$NMT" "reports once with console.error naming" "      \`\${component}: the control has no accessible name." "      \`The control has no accessible name."
    mutate "Named: the report of an icon button offers content as a name" src/internal/name.ts "$IBT" "reports once with console.error naming" "\${byAttributeOnly ? 'no non-blank aria-label or aria-labelledby' : 'no content and no non-blank aria-label or aria-labelledby'}" "no content and no non-blank aria-label or aria-labelledby"
    mutate "Named: the report throws" src/internal/name.ts "$NMT" "reports once with console.error naming" "    console.error(" "    throw new Error("
    # ---- review round 1: the mixed state without a render, owned role / aria-checked / type, the logical-property rule, the README duty
    CC_=test/css.ts; RD=test/readme-duty.ts
    mutate "Checkbox: the change handler no longer writes the mixed state back" $CB "$CBT" "controlled, with a handler that does nothing|controlled, with a parent that sets" "      if (controlled && indeterminate) element.indeterminate = true;" ""
    mutate "Checkbox: the mixed state is written back BEFORE the caller's handler" $CB "$CBT" "the caller handler runs before" "    try {
      onChange?.(event);" "    element.indeterminate = indeterminate;
    try {
      onChange?.(event);"
    mutate "Checkbox: an uncontrolled box also has the mixed state forced back after a click" $CB "$CBT" "uncontrolled: the click ends the mixed state" "if (controlled && indeterminate) element" "if (indeterminate) element"
    mutate "Checkbox: the write-back also runs for a controlled box that is not mixed" $CB "$CBT" "does not overwrite a caller who sets" "if (controlled && indeterminate) element.indeterminate = true;" "if (controlled) element.indeterminate = indeterminate;"
    mutate "Checkbox: a handler that throws skips the write-back" $CB "$CBT" "does not cost the controlled box" "    } finally {" "    } catch (error) {
      throw error;
    }
    {"
    mutate "Checkbox: a caller's role is forwarded" $CB "$CBT" "a role passed through a cast is dropped" " type=\"checkbox\" role={undefined} />" " type=\"checkbox\" />"
    mutate "Switch: a caller's aria-checked is forwarded" $SW "$SWT" "are not forwarded" " aria-checked={undefined}" ""
    mutate "Input: a caller's role is forwarded" $IN "$INT" "a role passed through a cast is dropped" "        role={undefined}
" ""
    mutate "Input: the type is always text again" $IN "$INT" "is the native type and keeps" "type={kind}" "type=\"text\""
    mutate "Input: password joins the allowed types" $IN "$INT" "falls back to text" "'tel', 'search'] as const" "'tel', 'search', 'password'] as const"
    mutate "Input: a type outside the list is passed on instead of falling back" $IN "$INT" "falls back to text" "INPUT_TYPES.find((t) => t === type) ?? 'text'" "type ?? 'text'"
    mutate "css: a margin-left in the Checkbox stylesheet" $CBC "$CC" "Checkbox: only logical properties" "  inline-size: var(--ds-space-inline-lg);" "  inline-size: var(--ds-space-inline-lg);
  margin-left: var(--ds-space-inline-lg);"
    mutate "css: a text-align: left in the Input stylesheet" $INC "$CC" "Input: only logical properties" "  text-align: start;" "  text-align: left;"
    TXT=test/text-control-css.test.ts
    mutate "css: the Input wrapper may no longer shrink in a flex row" $INC "$TXT" "Input stylesheet in a caller's flex row.*the wrapper" "  max-inline-size: 100%;
  min-inline-size: 0;
" "  max-inline-size: 100%;
"
    mutate "css: the Input error text no longer wraps an unbroken word" $INC "$TXT" "Input stylesheet in a caller's flex row.*the __error" "  color: var(--ds-color-text-negative);
  overflow-wrap: anywhere;
" "  color: var(--ds-color-text-negative);
"
    mutate "css: the Input label text no longer wraps an unbroken word" $INC "$TXT" "Input stylesheet in a caller's flex row.*the __label" "  line-height: var(--ds-line-height-normal);
  overflow-wrap: anywhere;
}

.ds-input__required" "  line-height: var(--ds-line-height-normal);
}

.ds-input__required"
    mutate "css: the Input hint text no longer wraps an unbroken word" $INC "$TXT" "Input stylesheet in a caller's flex row.*the __hint" "  color: var(--ds-color-text-secondary);
  overflow-wrap: anywhere;
" "  color: var(--ds-color-text-secondary);
"
    # ---- Textarea (Input's multi-line sibling): behaviour shared with Input, then what is its own (rows, block-axis resize, no clipping, no counter)
    TA=src/components/Textarea/Textarea.tsx; TAC=src/components/Textarea/Textarea.css; TAT=src/components/Textarea/Textarea.test.tsx; TCT=test/textarea-css.test.ts; BF=test/browser-floor.ts; BFT=test/browser-floor.test.ts
    mutate "Textarea: the label association is removed (no for/id)" $TA "$TAT" "accessible name is its visible label|ties the label" "<label className=\"ds-textarea__label\" htmlFor={fieldId}>" "<label className=\"ds-textarea__label\">"
    mutate "Textarea: aria-describedby drops the error when one is shown" $TA "$TAT" "describes the field by its error|hint and error together|keeps the error wired" "hasError ? errorId : undefined" "undefined"
    mutate "Textarea: aria-invalid is stuck on" $TA "$TAT" "carries no aria-invalid" "aria-invalid={invalid || hasError ? true : undefined}" "aria-invalid={true}"
    mutate "Textarea: the caller's props come after the component's own attributes" $TA "$R $TAT" "attributes the component owns" "      <textarea
        {...rest}
        ref={ref}" "      <textarea
        ref={ref}" "        aria-describedby={describedby === '' ? undefined : describedby}
      />" "        aria-describedby={describedby === '' ? undefined : describedby}
        {...rest}
      />"
    mutate "Textarea: a caller's role is forwarded" $TA "$TAT" "a role passed through a cast is dropped" "        role={undefined}
" ""
    mutate "Textarea: built from an input instead of a native textarea" $TA "$TAT" "native <textarea>" "      <textarea
        {...rest}" "      <input
        {...rest}"
    mutate "Textarea: the default number of rows is gone" $TA "$TAT" "shows TEXTAREA_DEFAULT_ROWS" "rows = TEXTAREA_DEFAULT_ROWS," "rows,"
    mutate "Textarea: the default number of rows is two" $TA "$TAT" "shows TEXTAREA_DEFAULT_ROWS" "TEXTAREA_DEFAULT_ROWS = 3;" "TEXTAREA_DEFAULT_ROWS = 2;"
    mutate "Textarea: a caller's rows are not passed on" $TA "$TAT" "shows TEXTAREA_DEFAULT_ROWS" "        rows={rows}
" ""
    mutate "Textarea: a live region appears next to the field (a half-built counter)" $TA "$TAT" "has no character counter" "      {hasError ? (
        <p id={errorId}" "      <span aria-live=\"polite\" />
      {hasError ? (
        <p id={errorId}"
    mutate "guard: a hard-coded colour in the Textarea stylesheet" $TAC "$G" "no stylesheet has a finding" "  color: var(--ds-color-text-secondary);" "  color: #cc0000;"
    mutate "css: a text-align: left in the Textarea stylesheet" $TAC "$CC" "Textarea: only logical properties" "  text-align: start;" "  text-align: left;"
    mutate "css: the Textarea resizes on both axes" $TAC "$TCT" "resizes on the block axis only" "  resize: vertical;" "  resize: both;"
    mutate "css: the Textarea box is cut off by an overflow rule" $TAC "$TCT" "declares no fixed or maximum block size" "  resize: vertical;" "  resize: vertical;
  overflow: hidden;"
    mutate "css: the Textarea gets a fixed block size" $TAC "$TCT" "declares no fixed or maximum block size" "  min-block-size: var(--ds-control-height-md);" "  min-block-size: var(--ds-control-height-md);
  block-size: var(--ds-control-height-md);"
    mutate "css: the Textarea loses its minimum block size" $TAC "$TCT" "never collapses below" "  min-block-size: var(--ds-control-height-md);
" ""
    mutate "css: the Textarea drifts from Input (the hint colour differs)" $TAC "$TCT" "is the Input stylesheet apart" "  color: var(--ds-color-text-secondary);" "  color: var(--ds-color-text-primary);"
    mutate "css: the Textarea wrapper may no longer shrink in a flex row" $TAC "$TXT" "Textarea stylesheet in a caller's flex row.*the wrapper" "  max-inline-size: 100%;
  min-inline-size: 0;
" "  max-inline-size: 100%;
"
    mutate "css: the Textarea error text no longer wraps an unbroken word" $TAC "$TXT" "Textarea stylesheet in a caller's flex row.*the __error" "  color: var(--ds-color-text-negative);
  overflow-wrap: anywhere;
" "  color: var(--ds-color-text-negative);
"
    mutate "browser floor: the resize property is no longer a listed feature" $BF "$BFT" "every property, value function" "  u('resize', 1, 4, 3),
" ""
    # ---- Select (a native single-select, Input's sibling): behaviour shared with Input, then what is its own (owned role / multiple / size, placeholder idiom, kept native indicator, no key handling)
    SE=src/components/Select/Select.tsx; SEC=src/components/Select/Select.css; SET=src/components/Select/Select.test.tsx; SCT=test/select-css.test.ts; SST=test/select-source.test.ts; SRT=test/select-readme.test.ts
    mutate "Select: the label association is removed (no for/id)" $SE "$SET" "accessible name is its visible label|ties the label" "<label className=\"ds-select__label\" htmlFor={fieldId}>" "<label className=\"ds-select__label\">"
    mutate "Select: aria-describedby drops the error when one is shown" $SE "$SET" "describes the select by its error|hint and error together|keeps the error wired" "hasError ? errorId : undefined" "undefined"
    mutate "Select: aria-describedby drops the hint when one is shown" $SE "$SET" "describes the select by its hint|hint and error together" "hasHint ? hintId : undefined" "undefined"
    mutate "Select: aria-invalid is stuck on" $SE "$SET" "carries no aria-invalid" "aria-invalid={invalid || hasError ? true : undefined}" "aria-invalid={true}"
    mutate "Select: the caller's props come after the component's own attributes" $SE "$R $SET" "attributes the component owns" "      <select
        {...rest}
        ref={ref}" "      <select
        ref={ref}" "        aria-describedby={describedby === '' ? undefined : describedby}
      >" "        aria-describedby={describedby === '' ? undefined : describedby}
        {...rest}
      >"
    mutate "Select: a caller's role is forwarded" $SE "$SET" "a role passed through a cast is dropped" "        role={undefined}
" ""
    mutate "Select: a role of listbox is written" $SE "$SET $SST" "a role passed through a cast is dropped|writes no role other than" "        role={undefined}" "        role=\"listbox\""
    mutate "Select: a caller's multiple is forwarded (a list box)" $SE "$SET" "multiple and size passed through a cast are dropped" "        multiple={undefined}
" ""
    mutate "Select: a caller's size is forwarded (a list box)" $SE "$SET" "multiple and size passed through a cast are dropped" "        size={undefined}
" ""
    mutate "Select: built from a div instead of a native select" $SE "$SET" "native single select with the combobox role" "      <select
        {...rest}" "      <div
        {...rest}" "      </select>" "      </div>"
    mutate "Select: the required attribute is not passed on" $SE "$SET" "marks a required select natively|fails the browser constraint validation" "        required={required}
" ""
    mutate "Select: the placeholder option is not disabled" $SE "$SET $SST" "renders the conventional first option|renders a native select and" "<option value=\"\" disabled>" "<option value=\"\">"
    mutate "Select: the placeholder option has a non-empty value (required validation cannot fire)" $SE "$SET" "renders the conventional first option|fails the browser constraint validation" "<option value=\"\" disabled>" "<option value=\"none\" disabled>"
    mutate "Select: the placeholder is not the default selection" $SE "$SET" "renders the conventional first option" "(defaultValue ?? (hasPlaceholder ? '' : undefined))" "defaultValue"
    mutate "Select: a defaultValue no longer wins over the placeholder" $SE "$SET" "a defaultValue wins over the placeholder" "(defaultValue ?? (hasPlaceholder ? '' : undefined))" "(hasPlaceholder ? '' : undefined)"
    mutate "Select: an empty placeholder string renders an option" $SE "$SET" "an empty placeholder string is no placeholder" "typeof placeholder === 'string' && placeholder !== ''" "typeof placeholder === 'string'"
    mutate "Select: a key handler is added" $SE "$SST" "writes no role other than" "        role={undefined}
" "        role={undefined}
        onKeyDown={() => undefined}
"
    mutate "Select: a change submits the form by itself (a change of context)" $SE "$SET" "never changes context by itself" "        role={undefined}
" "        role={undefined}
        onChange={(event) => {
          event.currentTarget.form?.requestSubmit();
        }}
"
    mutate "guard: a hard-coded colour in the Select stylesheet" $SEC "$G" "no stylesheet has a finding" "  color: var(--ds-color-text-secondary);" "  color: #cc0000;"
    mutate "css: a text-align: left in the Select stylesheet" $SEC "$CC" "Select: only logical properties" "  text-align: start;" "  text-align: left;"
    mutate "css: the Select draws its own appearance (the native indicator is dropped)" $SEC "$SCT" "keeps the native control" "  text-align: start;" "  text-align: start;
  appearance: none;"
    mutate "css: the Select draws a chevron as a background image" $SEC "$SCT" "keeps the native control" "  text-align: start;" "  text-align: start;
  background-image: var(--ds-chevron);"
    mutate "css: the Select gets a fixed block size" $SEC "$SCT" "declares no fixed or maximum block size" "  min-block-size: var(--ds-control-height-md);" "  min-block-size: var(--ds-control-height-md);
  block-size: var(--ds-control-height-md);"
    mutate "css: the Select truncates with its own text-overflow rule" $SEC "$SCT" "declares no fixed or maximum block size" "  text-align: start;" "  text-align: start;
  text-overflow: ellipsis;"
    mutate "css: the Select loses its minimum block size" $SEC "$SCT" "never collapses below" "  min-block-size: var(--ds-control-height-md);
" ""
    mutate "css: the Select may no longer shrink below its longest option" $SEC "$SCT" "may shrink below its longest option" "  inline-size: 100%;
  min-inline-size: 0;
" "  inline-size: 100%;
"
    mutate "css: the Select drifts from Input (the hint colour differs)" $SEC "$SCT" "is the Input stylesheet apart" "  color: var(--ds-color-text-secondary);" "  color: var(--ds-color-text-primary);"
    mutate "css: the Select wrapper may no longer shrink in a flex row" $SEC "$TXT" "Select stylesheet in a caller's flex row.*the wrapper" "  max-inline-size: 100%;
  min-inline-size: 0;
" "  max-inline-size: 100%;
"
    mutate "css: the Select error text no longer wraps an unbroken word" $SEC "$TXT" "Select stylesheet in a caller's flex row.*the __error" "  color: var(--ds-color-text-negative);
  overflow-wrap: anywhere;
" "  color: var(--ds-color-text-negative);
"
    mutate "readme: a component with no README section (Select)" README.md "$CR" "Select: has its own section" "## Select
" "## Selectx
"
    mutate "readme: the public-surface paragraph no longer names SelectProps" README.md "$CR" "Select: the public-surface paragraph names it" "Also \`Select\` and its type \`SelectProps\`. " ""
    mutate "readme: Select no longer says it is native only" README.md "$SRT" "says it is native only and why" "No custom listbox, no \`role\` override, no key handling" "A custom listbox, a \`role\` override, key handling"
    mutate "readme: Select no longer says the native indicator is kept" README.md "$SRT" "says the native indicator is kept" "the native indicator is kept" "the native indicator is drawn"
    mutate "readme: Select no longer says the placeholder is not hidden" README.md "$SRT" "says what the placeholder option is" "The option is not \`hidden\`" "The option is \`hidden\`"
    mutate "readme: Select no longer carries the on-input warning" README.md "$SRT" "warns that a change must not change context" "(3.2.2 On Input)" "(3.2.2)"
    mutate "readme: Select no longer says why there is no read-only state" README.md "$SRT" "says there is no read-only state" "no \`readonly\` attribute" "a \`readonly\` attribute"
    rows_away Select
    # the types: a select that allows multiple, size, an array value, a role or no label stops refusing it, and the typechecker turns RED (the clean tree was GREEN above)
    flush_jobs
    ts_mutant() { # <name> <old> <new> : one edit of Select.tsx must turn the typecheck RED
      tsc_mutant "Select $1" "$SE" "$2" "$3"
    }
    ts_mutant "multiple allowed (a list box compiles)" "'role' | 'multiple' | 'size'" "'role' | 'size'"
    ts_mutant "size allowed (a list box compiles)" "'multiple' | 'size' | 'value'" "'multiple' | 'value'"
    ts_mutant "array value allowed" "  value?: string | number;" "  value?: string | number | readonly string[];"
    ts_mutant "array defaultValue allowed" "  defaultValue?: string | number;" "  defaultValue?: string | number | readonly string[];"
    ts_mutant "role allowed" "Omit<ComponentPropsWithRef<'select'>, 'role' |" "Omit<ComponentPropsWithRef<'select'>,"
    ts_mutant "label optional (a select with no name compiles)" "  label: ReactNode;" "  label?: ReactNode;"
    # ---- Link (a styled native anchor): the element, the refusal of a javascript: URL, rel and the new-window words, the underline rule, what the types refuse, the README decisions
    LK=src/components/Link/Link.tsx; LKC=src/components/Link/Link.css; LKT=src/components/Link/Link.test.tsx; LCT=test/link-css.test.ts; LST=test/link-source.test.ts; LRT=test/link-readme.test.ts; LBF=test/browser-floor.ts; LBFT=test/browser-floor.test.ts
    mutate "Link: built from a div with a role instead of a native anchor" $LK "$LKT" "renders a real" "    <a
      {...callerProps(rest, safeHref === undefined)}" "    <div
      role=\"link\"
      {...callerProps(rest, safeHref === undefined)}" "    </a>" "    </div>"
    mutate "Link: the href is not written" $LK "$LKT" "renders a real" "      href={safeHref}
" ""
    mutate "Link: a javascript: URL is written as the href" $LK "$LKT" "writes no href for" "typeof href === 'string' && !isScriptUrl(href) ? href : undefined" "typeof href === 'string' ? href : undefined"
    mutate "Link: a href that is not a string is not handled" $LK "$LKT" "not a string" "typeof href === 'string' && " ""
    mutate "Link: the scheme is compared case sensitively" $LK "$LKT" "writes no href for" "/^javascript:/i" "/^javascript:/"
    mutate "Link: leading controls and spaces are not stripped before the scheme is read" $LK "$LKT" "writes no href for" "[\\u0000-\\u0020]+" "[\\u0020]+"
    mutate "Link: tabs and newlines inside the scheme are not removed" $LK "$LKT" "writes no href for" "[\\t\\n\\r]" "[\\r]"
    mutate "Link: a carriage return inside the scheme is not removed" $LK "$LKT" "writes no href for" "[\\t\\n\\r]" "[\\t\\n]"
    mutate "Link: a spelling of href in another case reaches the DOM (the case of owned attributes is compared as written)" $LK "$LKT" "prop through a spread cannot reach" "    const lower = key.toLowerCase();" "    const lower = key;"
    mutate "Link: the xlink spellings of href are not owned" $LK "$LKT" "prop through a spread cannot reach" "['href', 'xlink:href', 'xlinkhref', 'target'," "['href', 'target',"
    mutate "Link: a target in another case is not owned" $LK "$LKT" "TARGET, REL and ROLE through a spread" "'xlinkhref', 'target', 'rel'," "'xlinkhref', 'rel',"
    mutate "Link: a rel in another case is not owned" $LK "$LKT" "TARGET, REL and ROLE through a spread" "'target', 'rel', 'role'," "'target', 'role',"
    mutate "Link: a role in another case is not owned" $LK "$LKT" "TARGET, REL and ROLE through a spread" "'rel', 'role', 'aria-label'," "'rel', 'aria-label',"
    mutate "Link: an aria-label in another case is not owned" $LK "$LKT" "aria-label and aria-labelledby in another case" "'role', 'aria-label', 'aria-labelledby', 'dangerouslysetinnerhtml']" "'role']"
    mutate "Link: the raw markup prop is not owned (it reaches the element and the render throws)" $LK "test/link-types.test.tsx" "the raw-markup prop in any case is dropped" ", 'dangerouslysetinnerhtml'];" "];"
    mutate "Link: a refused link keeps its tabIndex" $LK "$LKT" "drops tabIndex and every" "lower === 'tabindex' || ACTIVATION_HANDLER.test(key)" "ACTIVATION_HANDLER.test(key)"
    mutate "Link: a refused link keeps its handlers" $LK "$LKT" "drops tabIndex and every" "lower === 'tabindex' || ACTIVATION_HANDLER.test(key)" "lower === 'tabindex'"
    mutate "Link: the handlers and tabIndex are never dropped" $LK "$LKT" "drops tabIndex and every|writes no href for" "callerProps(rest, safeHref === undefined)}
      ref={ref}" "callerProps(rest, false)}
      ref={ref}"
    mutate "Link: a refused link keeps its double click handler" $LK "$LKT" "drops tabIndex and every" "|dblclick|doubleclick|" "|dblclick|"
    mutate "Link: a refused link keeps its key handlers" $LK "$LKT" "drops tabIndex and every" "|keydown|keyup|keypress)" ")"
    mutate "Link: a refused link keeps its capture-phase handlers" $LK "$LKT" "drops tabIndex and every" "(capture)?\$/i" "\$/i"
    mutate "Link: a link with an accepted href loses its handlers" $LK "$LKT" "control: the same handlers all run" "(refused && (lower === 'tabindex'" "(!refused && (lower === 'tabindex'"
    mutate "Link: the target is compared without lowercasing" $LK "$LKT" "is _blank: the words|is written as" ".replace(/[A-Z]/g, (letter) => String.fromCharCode(letter.charCodeAt(0) + 32))" ""
    mutate "Link: the target is not trimmed" $LK "$LKT" "is _blank: the words" "target.replace(/^[\\t\\n\\f\\r ]+|[\\t\\n\\f\\r ]+\$/g, '')" "target"
    mutate "Link: a named browsing context is kept as the target" $LK "$LKT" "names no keyword" "return TARGET_KEYWORDS.find((keyword) => keyword === text);" "return TARGET_KEYWORDS.find((keyword) => keyword === text) ?? text;"
    mutate "Link: the target keyword is written as the caller spelled it" $LK "$LKT" "is written as" "target={opensNew ? '_blank' : keyword === '_blank' ? undefined : keyword}" "target={opensNew ? '_blank' : keyword === '_blank' ? undefined : target}"
    mutate "Link: a target that is not a string is read as a keyword" $LK "$LKT" "a target that is not a string is absent too" "  if (typeof target !== 'string') return undefined;
" "  if (typeof target !== 'string') return 'x';
"
    mutate "Link: the words lose the space that separates them from the text" $LK "$LKT" "target _blank adds rel noopener noreferrer and the words" "{\` \${cue}\`}" "{cue}"
    mutate "Link: the words lose the space that separates them from an aria-label" $LK "$LKT" "puts the words into aria-label" "\`\${label} \${cue}\`" "\`\${label}\${cue}\`"
    mutate "Link: the caller's rel is replaced, not merged" $LK "$LKT" "merges the rel" "(rel ?? '')" "''"
    mutate "Link: noreferrer is not added" $LK "$LKT" "adds rel noopener noreferrer|merges the rel" "['noopener', 'noreferrer']" "['noopener']"
    mutate "Link: noopener is not added" $LK "$LKT" "adds rel noopener noreferrer|merges the rel" "['noopener', 'noreferrer']" "['noreferrer']"
    mutate "Link: a token the caller already has is added again" $LK "$LKT" "no duplicate token" "if (!tokens.some((token) => token.toLowerCase() === required))" "if (true)"
    mutate "Link: the rel is rewritten for a link that opens in the same window" $LK "$LKT" "no target and no rel by default|leaves the rel" "rel={opensNew ? mergeRel(rel) : rel}" "rel={mergeRel(rel)}"
    mutate "Link: the rel is never merged" $LK "$LKT" "adds rel noopener noreferrer" "rel={opensNew ? mergeRel(rel) : rel}" "rel={rel}"
    mutate "Link: a _blank target is written without its words" $LK "$LKT $LST" "no usable words|writes the _blank target" "target={opensNew ? '_blank' : keyword === '_blank' ? undefined : keyword}" "target={target}"
    mutate "Link: the words of a blank label count as words" $LK "$LKT" "no usable words" "newWindowLabel.trim() !== ''" "newWindowLabel !== ''"
    mutate "Link: the new-window words are not rendered" $LK "$LKT" "adds rel noopener noreferrer and the words" "      {opensNew ? (" "      {false ? ("
    mutate "Link: the words are not added to an aria-label" $LK "$LKT" "puts the words into aria-label" "opensNew && label !== undefined" "false"
    mutate "Link: the words are not added to an aria-labelledby" $LK "$LKT" "puts the words into aria-label" "opensNew && labelledby !== undefined" "false"
    mutate "Link: the words have no id for aria-labelledby to point at" $LK "$LKT" "puts the words into aria-label" "<span id={cueId} className=\"ds-link__cue\">" "<span className=\"ds-link__cue\">"
    mutate "Link: a caller's role is forwarded" $LK "$LKT $LST" "writes no role" "      role={undefined}
" ""
    mutate "Link: a role of link is written" $LK "$LKT $LST" "writes no role" "      role={undefined}" "      role=\"link\""
    mutate "Link: the default variant is standalone" $LK "$LKT" "inline by default" "variant = 'inline'" "variant = 'standalone'"
    mutate "Link: a third variant" $LK "$LKT" "one modifier per variant" "['inline', 'standalone'] as const" "['inline', 'standalone', 'plain'] as const"
    mutate "Link: the leading icon is not hidden from assistive technology" $LK "$LKT" "icons are decorative" "<span className=\"ds-link__icon ds-link__icon--leading\" aria-hidden=\"true\">" "<span className=\"ds-link__icon ds-link__icon--leading\">"
    mutate "Link: the trailing icon is not hidden from assistive technology" $LK "$LKT" "icons are decorative" "<span className=\"ds-link__icon ds-link__icon--trailing\" aria-hidden=\"true\">" "<span className=\"ds-link__icon ds-link__icon--trailing\">"
    mutate "Link: an empty icon slot renders its wrapper" $LK "$LKT" "empty icon slot" "isPresent(leadingIcon)" "leadingIcon !== undefined"
    mutate "Link: a key handler is added" $LK "$LST" "writes no role" "      role={undefined}" "      role={undefined}
      onKeyDown={() => undefined}"
    mutate "Link: the link navigates by script" $LK "$LST" "renders a native anchor and nothing" "  const cueId = useId();" "  const cueId = useId();
  const go = () => window.location.assign('/');"
    mutate "guard: a hard-coded colour in the Link stylesheet" $LKC "$G" "no stylesheet has a finding" "  color: var(--ds-color-text-link);" "  color: #0000cc;"
    mutate "css: a margin-right in the Link stylesheet" $LKC "$CC" "Link: only logical properties" "  margin-inline-end: var(--ds-space-inline-sm);" "  margin-right: var(--ds-space-inline-sm);"
    mutate "css: the inline link loses its underline" $LKC "$LCT" "underlined at rest" "  text-decoration: underline;
  text-decoration-thickness: var(--ds-border-width-thin);" "  text-decoration: none;
  text-decoration-thickness: var(--ds-border-width-thin);"
    mutate "css: the hover rule removes the underline from an inline link" $LKC "$LCT" "underlined at rest" "  color: var(--ds-color-text-link-hover);
  text-decoration-thickness: var(--ds-border-width-medium);" "  color: var(--ds-color-text-link-hover);
  text-decoration: none;
  text-decoration-thickness: var(--ds-border-width-medium);"
    mutate "css: the standalone link gains no underline on keyboard focus" $LKC "$LCT" "hover AND on keyboard focus" ",
.ds-link--standalone:any-link:focus-visible {" " {"
    mutate "css: the standalone link gains no underline on hover" $LKC "$LCT" "hover AND on keyboard focus" ".ds-link--standalone:any-link:hover,
" ""
    mutate "css: the link colour differs on hover no more" $LKC "$LCT" "hover changes the colour" "  color: var(--ds-color-text-link-hover);" "  color: var(--ds-color-text-link);"
    mutate "css: a visited colour is styled" $LKC "$LCT" "styles no visited colour" ".ds-link:focus-visible {" ".ds-link:visited {
  color: var(--ds-color-text-secondary);
}

.ds-link:focus-visible {"
    mutate "css: the standalone rule is not on :any-link" $LKC "$LCT" "every rule that styles the link" ".ds-link--standalone:any-link {
  display: inline-block;" ".ds-link--standalone {
  display: inline-block;"
    mutate "css: the focus ring is removed" $LKC "$LCT" "draws the focus ring" "  outline: var(--ds-border-width-medium) solid var(--ds-color-border-focus);" "  outline: none;"
    mutate "css: a long unbroken label no longer wraps" $LKC "$LCT" "wraps a long unbroken label" "  overflow-wrap: anywhere;
" ""
    mutate "css: the standalone link loses its block padding" $LKC "$LCT" "24 pixel target" "  padding-block: var(--ds-space-inset-sm);" "  padding-block: var(--ds-space-inset-xs);"
    mutate "css: the standalone link loses its minimum inline size" $LKC "$LCT" "24 pixel target" "  max-inline-size: 100%;
  min-inline-size: var(--ds-space-inline-lg);
" "  max-inline-size: 100%;
"
    mutate "css: the Link inline variant gains its block padding again" $LKC "$LCT" "inline link has no block padding" "  overflow-wrap: anywhere;
  border-radius: var(--ds-radius-sm);" "  overflow-wrap: anywhere;
  padding-block: var(--ds-space-inset-xs);
  border-radius: var(--ds-radius-sm);"
    mutate "css: the Link inline variant becomes inline-block" $LKC "$LCT" "inline link has no block padding" "  overflow-wrap: anywhere;
  border-radius: var(--ds-radius-sm);" "  overflow-wrap: anywhere;
  display: inline-block;
  border-radius: var(--ds-radius-sm);"
    mutate "css: the icon is no longer an atomic inline" $LKC "$LCT" "atomic inline" "  display: inline-flex;
  flex: none;
  align-items: center;" "  display: flex;
  flex: none;
  align-items: center;"
    mutate "css: the new-window words are removed from the accessibility tree" $LKC "$LCT" "visually hidden idiom" "  white-space: nowrap;" "  white-space: nowrap;
  display: none;"
    mutate "css: the new-window words are no longer clipped" $LKC "$LCT" "visually hidden idiom" "  clip: rect(0 0 0 0);
" ""
    mutate "browser floor: text-decoration is no longer a listed feature" $LBF "$LBFT" "every property, value function" "u('text-decoration', 1, 1, 1), " ""
    mutate "browser floor: the thickness of the underline becomes a required feature (the floor moves)" $LBF "$LBFT" "README contains the computed sentence" "row('text-decoration-thickness', 89, 89, 70, 12.1, 'enhancement'," "row('text-decoration-thickness', 89, 89, 70, 12.1, 'required',"
    mutate "readme: a component with no README section (Link)" README.md "$CR" "Link: has its own section" "## Link
" "## Linkx
"
    mutate "readme: the public-surface paragraph no longer names LinkProps" README.md "$CR" "Link: the public-surface paragraph names it" "Also \`Link\`, \`LINK_VARIANTS\` and the types \`LinkProps\`, \`LinkVariant\`. " ""
    mutate "readme: Link no longer says href is required" README.md "$LRT" "says a link is a destination" "\`href\` is REQUIRED by the type" "\`href\` is optional in the type"
    mutate "readme: Link no longer says javascript: is refused" README.md "$LRT" "refused at run time, how" "**\`javascript:\` is refused at run time.**" "**\`javascript:\` is allowed.**"
    mutate "readme: Link no longer says it does not throw" README.md "$LRT" "refused at run time, how" "It does not throw:" "It throws:"
    mutate "readme: Link no longer says visited is unstyled" README.md "$LRT" "says visited is not styled" "**Visited is not styled.**" "**Visited is styled.**"
    mutate "readme: Link no longer says the rel is merged" README.md "$LRT" "what target _blank does" "merged into the caller's own" "replacing the caller's own"
    mutate "readme: Link no longer cites the new-window technique" README.md "$LRT" "what target _blank does" "@all:G201" "G20x"
    mutate "readme: Link no longer says what the size check measures" README.md "$LRT" "target-size claim" "EVERY enabled \`a[href]\`" "SOME enabled \`a[href]\`"
    mutate "readme: Link no longer says what is not here (a router)" README.md "$LRT" "what is not here" "(1) A router." "(1) Routing."
    mutate "readme: Link no longer says aria-disabled still navigates" README.md "$LRT" "what is not here" "\`aria-disabled\` on an anchor" "\`aria-current\` on an anchor"
    mutate "readme: Link no longer says what the type cannot refuse" README.md "$LRT" "says what the Name rule refuses" "cannot refuse a \`string\` that turns out empty at run time" "refuses a \`string\` that turns out empty at run time"
    mutate "readme: Link no longer says the empty name is reported once" README.md "$LRT" "says what the Name rule refuses" "ONCE per mounted instance" "on every render"
    mutate "readme: Link says again that a nameless link never compiles" README.md "$LRT" "says what the Name rule refuses" "@all:refuses a control WRITTEN with no content and no name" "with neither children nor a name does not compile"
    mutate "readme: Link no longer says owned attributes are dropped in every spelling" README.md "$LRT" "says the owned attributes are dropped" "**Owned attributes, in every spelling.**" "**Owned attributes.**"
    mutate "readme: Link no longer says the target keyword is normalised" README.md "$LRT" "says the owned attributes are dropped" "NORMALISED keyword" "caller's keyword"
    mutate "readme: Link says again that a refused link keeps its handlers" README.md "$LRT" "says a refused link drops its handlers" "drops the \`tabIndex\` and every click, pointer and key-press handler" "keeps the \`tabIndex\` and every click, pointer and key-press handler"
    mutate "readme: Link no longer says standalone is not for a sentence" README.md "$LRT" "says standalone is never used inside a sentence" "**Never use \`standalone\` inside a sentence.**" "**Use \`standalone\` anywhere.**"
    mutate "readme: Link no longer names the Inline exception of the target size criterion" README.md "$LRT" "an inline link relies on the Inline exception" "has an exception, \"Inline\":" "has an exception, \"Block\":"
    mutate "readme: Link no longer says what a caller must not do with the inline variant" README.md "$LRT" "an inline link relies on the Inline exception" "What a caller must not do" "What a caller may do"
    mutate "css: Link forced-colours rule no longer underlines the standalone variant" $LKC "$LCT" "in forced colours a standalone link is underlined" "  .ds-link--standalone:any-link {
    text-decoration: underline;" "  .ds-link--standalone:any-link {
    text-decoration: none;"
    mutate "css: Link forced-colours underline is on the inline variant instead" $LKC "$LCT" "in forced colours a standalone link is underlined" "  .ds-link--standalone:any-link {
    text-decoration: underline;" "  .ds-link:any-link {
    text-decoration: underline;"
    mutate "css: Link icon-only border is drawn in a visible colour" $LKC "$LCT" "icon-only link has a transparent border" "  border: var(--ds-border-width-thin) solid transparent;" "  border: var(--ds-border-width-thin) solid currentcolor;"
    mutate "css: Link icon-only border does not use the width token" $LKC "$LCT $G" "icon-only link has a transparent border|no stylesheet has a finding" "  border: var(--ds-border-width-thin) solid transparent;" "  border: 1px solid transparent;"
    mutate "css: Link icon-only box loses its minimum block size" $LKC "$LCT" "icon-only link is not exempt" "  min-block-size: var(--ds-space-inline-lg);
" ""
    mutate "css: Link icon-only box loses its minimum inline size" $LKC "$LCT" "icon-only link is not exempt" "  justify-content: center;
  min-inline-size: var(--ds-space-inline-lg);
" "  justify-content: center;
"
    mutate "css: Link icon-only box is no longer border-box" $LKC "$LCT" "icon-only link is not exempt" "  box-sizing: border-box;
  align-items: center;" "  align-items: center;"
    mutate "css: Link icon-only box is no longer a flex box" $LKC "$LCT" "icon-only link is not exempt" ".ds-link--icon-only:any-link {
  display: inline-flex;" ".ds-link--icon-only:any-link {
  display: inline;"
    mutate "css: Link standalone icon-only rule undoes the display of the icon-only box" $LKC "$LCT" "icon-only link is not exempt" ".ds-link--standalone.ds-link--icon-only:any-link {
  padding-block:" ".ds-link--standalone.ds-link--icon-only:any-link {
  display: inline-block;
  padding-block:"
    mutate "css: Link icon-only box gets a negative margin again" $LKC "$LCT" "icon-only link has a transparent border" "  vertical-align: middle;
  border:" "  vertical-align: middle;
  margin-inline: calc(-1 * var(--ds-border-width-thin));
  border:"
    mutate "css: Link standalone icon-only box does not pay for the border with its padding" $LKC "$LCT" "icon-only link has a transparent border" "  padding-inline: calc(var(--ds-space-inline-xs) - var(--ds-border-width-thin));" "  padding-inline: var(--ds-space-inline-xs);"
    mutate "css: Link inline variant gets a border" $LKC "$LCT" "icon-only link has a transparent border" "  border-radius: var(--ds-radius-sm);
}

.ds-link:any-link:hover {" "  border-radius: var(--ds-radius-sm);
  border: var(--ds-border-width-thin) solid transparent;
}

.ds-link:any-link:hover {"
    mutate "Link: the icon-only modifier is never written" $LK "$LKT" "icon-only modifier exactly when" "iconOnly && 'ds-link--icon-only'" "false && 'ds-link--icon-only'"
    mutate "Link: the icon-only modifier is always written" $LK "$LKT" "icon-only modifier exactly when" "iconOnly && 'ds-link--icon-only'" "true && 'ds-link--icon-only'"
    rows_away Link
    # the types: a link with no href, a role, a new window without its words, the words without a new window, a named browsing context or no name stops being refused, and the typechecker turns RED
    flush_jobs
    lk_ts_mutant() { # <name> <old> <new> : one edit of Link.tsx must turn the typecheck RED
      tsc_mutant "Link $1" "$LK" "$2" "$3"
    }
    lk_ts_mutant "href optional (a link with no address compiles)" "    href: string;" "    href?: string;"
    lk_ts_mutant "role allowed" "'children' | RawMarkupProp | 'href' | 'role' | 'target'>" "'children' | RawMarkupProp | 'href' | 'target'>"
    lk_ts_mutant "raw markup prop allowed (the link accepts a caller's markup string)" "'children' | RawMarkupProp | 'href' | 'role' | 'target'>" "'children' | 'href' | 'role' | 'target'>"
    ix_ts_mutant() { # <name> <old> <new> : one edit of src/index.ts must turn the typecheck RED
      tsc_mutant "index $1" src/index.ts "$2" "$3"
    }
    ix_ts_mutant "Named: NameContent is not exported (a wrapper cannot name the type the README shows)" "export type { NameContent, NamedByAttribute } from" "export type { NamedByAttribute } from"
    lk_ts_mutant "_blank allowed without its words" "target?: '_self' | '_parent' | '_top'; newWindowLabel?: undefined };" "target?: '_self' | '_parent' | '_top' | '_blank'; newWindowLabel?: undefined };"
    lk_ts_mutant "the words optional with _blank" "type NewWindow = { target: '_blank'; newWindowLabel: string };" "type NewWindow = { target: '_blank'; newWindowLabel?: string };"
    lk_ts_mutant "the words allowed without a new window" "target?: '_self' | '_parent' | '_top'; newWindowLabel?: undefined };" "target?: '_self' | '_parent' | '_top'; newWindowLabel?: string };"
    lk_ts_mutant "a named browsing context allowed" "type SameWindow = { target?: '_self' | '_parent' | '_top';" "type SameWindow = { target?: string;"
    lk_ts_mutant "name optional (an unnamed icon-only link compiles)" "  Named<L> & {" "  (Named<L> | Record<never, never>) & {"
    # ---- RadioGroup (a fieldset with a legend over native radios that share a name): the group's name, the shared name, required, the error on the
    # group, disabled, controlled and uncontrolled, no key handling of its own; its stylesheet starts with Checkbox's and keeps the native radio.
    RG=src/components/RadioGroup/RadioGroup.tsx; RGC=src/components/RadioGroup/RadioGroup.css; RGT=src/components/RadioGroup/RadioGroup.test.tsx; RCT=test/radio-group-css.test.ts
    mutate "RadioGroup: the legend is no longer a legend (the group loses its name)" $RG "$RGT" "is a fieldset exposed as a radio group" "      <legend className=\"ds-radio-group__legend\">" "      <span className=\"ds-radio-group__legend\">" "      </legend>" "      </span>"
    mutate "RadioGroup: built from a div instead of a native fieldset" $RG "$RGT" "is a fieldset exposed as a radio group|disables every option natively" "    <fieldset
" "    <div
" "    </fieldset>" "    </div>"
    mutate "RadioGroup: every group gets the same name (generated names are constant)" $RG "$RGT" "two groups on a page never merge" "const groupName = name !== undefined && name !== '' ? name : generated;" "const groupName = name !== undefined && name !== '' ? name : 'radio-group';"
    mutate "RadioGroup: the caller's name is ignored" $RG "$RGT" "uses the caller name when given" "const groupName = name !== undefined && name !== '' ? name : generated;" "const groupName = generated;"
    mutate "RadioGroup: the options no longer get the shared name" $RG "$RGT" "gives every option the same name" "        name={group?.name}" "        name={undefined}"
    mutate "RadioGroup: required is no longer written on the options" $RG "$RGT" "required is written on every option|satisfied by any one option" "        required={group?.required}" "        required={undefined}"
    mutate "RadioGroup: the group role is removed (a plain group)" $RG "$RGT" "is a fieldset exposed as a radio group" "      role=\"radiogroup\"
" ""
    mutate "RadioGroup: aria-invalid is stuck on" $RG "$RGT" "carries no aria-invalid" "aria-invalid={hasError ? true : undefined}" "aria-invalid={true}"
    mutate "RadioGroup: the error is no longer part of the group's description" $RG "$RGT" "describes the group by its error|caller description, then the hint" "hasError ? errorId : undefined" "undefined"
    mutate "RadioGroup: the hint is no longer part of the group's description" $RG "$RGT" "describes the group by its hint|caller description, then the hint" "hasHint ? hintId : undefined" "undefined"
    mutate "RadioGroup: an empty error string counts as an error" $RG "$RGT" "an empty error or hint string is none" "const hasError = isPresent(error);" "const hasError = error !== undefined;"
    mutate "RadioGroup: the error is no longer an alert" $RG "$RGT" "describes the group by its error" "className=\"ds-radio-group__error\" role=\"alert\"" "className=\"ds-radio-group__error\""
    mutate "RadioGroup: the required asterisk is exposed to assistive technology" $RG "$RGT" "required is written on every option" "className=\"ds-radio-group__required\" aria-hidden=\"true\"" "className=\"ds-radio-group__required\""
    mutate "RadioGroup: a caller's role or aria-invalid wins over the component's (props after its own)" $RG "$R $RGT" "attributes the component owns|owns its role and its invalid state" "      aria-describedby={describedby === '' ? undefined : describedby}
    >" "      aria-describedby={describedby === '' ? undefined : describedby}
      {...rest}
    >"
    mutate "RadioGroup: an option's own type, role, name and required are replaced by the caller's" $RG "$R $RGT" "attributes the component owns|owns type, role, name and required" "        role={undefined}
" "        role={undefined}
        {...rest}
"
    mutate "RadioGroup: the group forces its options enabled (disabled=false after the fieldset's)" $RG "$RGT" "an option cannot be re-enabled individually|disables every option natively" "      role=\"radiogroup\"
" "      role=\"radiogroup\"
      disabled={false}
"
    mutate "RadioGroup: the controlled value no longer drives the options" $RG "$RGT" "controlled: follows the value prop" "{ checked: group.value === value }" "{ defaultChecked: group.value === value }"
    mutate "RadioGroup: the default value is ignored" $RG "$RGT" "uncontrolled: starts from defaultValue" "{ checked: group.selected === value }" "{}"
    mutate "RadioGroup: the group's onChange is never called" $RG "$RGT" "starts from defaultValue and follows the user|runs as well as the group" "    group?.onChange?.(event);
" ""
    mutate "RadioGroup: an option's own onChange is never called" $RG "$RGT" "runs as well as the group" "    onChange?.(event);
    group?.onChange?.(event);
" "    group?.onChange?.(event);
"
    mutate "RadioGroup: an unknown orientation is passed on instead of falling back to block" $RG "$RGT" "follow orientation" "RADIO_GROUP_ORIENTATIONS.find((o) => o === orientation) ?? 'block'" "orientation ?? 'block'"
    mutate "RadioGroup: a key handler is added to the option (it would compete with the platform)" $RG "$RGT" "sets no tabindex anywhere" "        type=\"radio\"
" "        type=\"radio\"
        onKeyDown={() => undefined}
"
    mutate "RadioGroup: a roving tabindex is added to the option" $RG "$RGT" "sets no tabindex anywhere" "        type=\"radio\"
" "        type=\"radio\"
        tabIndex={-1}
"
    mutate "RadioGroup: the option is built from a div with a radio role" $RG "$RGT" "is a fieldset exposed as a radio group" "      <input
" "      <div role=\"radio\" aria-checked={false}
" "        role={undefined}
      />" "        role={undefined}
      ></div>"
    mutate "guard: a hard-coded length in the RadioGroup stylesheet" $RGC "$G" "no stylesheet has a finding" "  inline-size: var(--ds-space-inline-lg);" "  inline-size: 18px;"
    mutate "css: a margin-left in the RadioGroup stylesheet" $RGC "$CC" "RadioGroup: only logical properties" "  margin-inline-start: var(--ds-space-inline-xs);" "  margin-left: var(--ds-space-inline-xs);"
    mutate "css: the RadioGroup drifts from Checkbox (the accent colour differs)" $RGC "$RCT" "starts with the Checkbox stylesheet" "  accent-color: var(--ds-color-action-primary-default);" "  accent-color: var(--ds-color-text-primary);"
    mutate "css: the radio is redrawn with an appearance reset" $RGC "$RCT" "keeps the radio the browser draws" "  accent-color: var(--ds-color-action-primary-default);" "  appearance: none;
  accent-color: var(--ds-color-action-primary-default);"
    mutate "css: a painted dot replaces the native one" $RGC "$RCT" "keeps the radio the browser draws" ".ds-radio-group__error {" ".ds-radio-group__control::after {
  content: '';
}

.ds-radio-group__error {"
    mutate "css: the inline layout no longer wraps" $RGC "$RCT" "the inline layout wraps" "  flex-wrap: wrap;" "  flex-wrap: nowrap;"
    mutate "css: the group keeps the fieldset's minimum width" $RGC "$RCT" "the group \(not the drawn circle" "  min-inline-size: 0;
  max-inline-size: 100%;
  margin: 0;" "  max-inline-size: 100%;
  margin: 0;"
    mutate "css: the group clips its content" $RGC "$RCT" "the group \(not the drawn circle" "  border: 0;
" "  border: 0;
  overflow: hidden;
"
    mutate "css: a disabled group keeps the pointer cursor" $RGC "$RCT" "the disabled group greys" ".ds-radio-group:disabled .ds-radio-group__hint {
  color: var(--ds-color-text-disabled);
  cursor: not-allowed;" ".ds-radio-group:disabled .ds-radio-group__hint {
  color: var(--ds-color-text-disabled);
  cursor: pointer;"
    mutate "browser floor: flex-wrap and align-self are no longer listed features" $BF "$BFT" "every property, value function" "  u('flex-wrap', 29, 28, 9), u('align-self', 29, 20, 9),
" ""
    # ---- the form controls' shared id helper, the RadioGroup's own selection state and owned attributes, the hint's lack of a role, and the sheet pins
    FID=src/internal/fieldId.ts
    for c in Input Textarea Select; do
      case "$c" in Input) ct="$INT";; Textarea) ct="$TAT";; Select) ct="$SET";; esac
      mutate "$c: the id helper takes an empty id as the caller's (the old nullish fallback)" $FID "$ct" "$c id the caller leaves unusable" "const usable = typeof id === 'string' && USABLE_ID.test(id);" "const usable = id !== undefined;"
      mutate "$c: the id helper keeps an id with whitespace" $FID "$ct" "$c id the caller leaves unusable" "const usable = typeof id === 'string' && USABLE_ID.test(id);" "const usable = typeof id === 'string' && id !== '';"
      mutate "$c: the id helper never reports a replaced caller id" $FID "$ct" "$c id the caller leaves unusable" "id === undefined || usable ? undefined :" "true ? undefined :"
      mutate "$c: the id helper reports an absent id too" $FID "$ct" "$c id the caller leaves unusable" "id === undefined || usable ? undefined :" "usable ? undefined :"
    done
    mutate "Input: the hint is a live region" $IN "$INT" "Input id the caller leaves unusable" "<p id={hintId} className=\"ds-input__hint\">" "<p id={hintId} className=\"ds-input__hint\" role=\"alert\">"
    mutate "Textarea: the hint is a live region" $TA "$TAT" "Textarea id the caller leaves unusable" "<p id={hintId} className=\"ds-textarea__hint\">" "<p id={hintId} className=\"ds-textarea__hint\" role=\"alert\">"
    mutate "Select: the hint is a live region" $SE "$SET" "Select id the caller leaves unusable" "<p id={hintId} className=\"ds-select__hint\">" "<p id={hintId} className=\"ds-select__hint\" role=\"alert\">"
    mutate "RadioGroup: the form reset listener is never attached" $RG "$RGT" "a reset returns the group to defaultValue|exactly one reset listener" "    owner.addEventListener('reset', onReset);
" ""
    mutate "RadioGroup: a cancelled form reset is still applied" $RG "$RGT" "a cancelled reset keeps the selection" "        if (!event.defaultPrevented) setSelected(defaultValue);" "        setSelected(defaultValue);"
    mutate "RadioGroup: the controlled group reacts to a form reset" $RG "$RGT" "controlled: a reset changes nothing" "    if (controlled || !owner) return undefined;" "    if (!owner) return undefined;"
    mutate "RadioGroup: the form reset listener is not removed" $RG "$RGT" "removed again on unmount" "      owner.removeEventListener('reset', onReset);
" ""
    mutate "RadioGroup: the option no longer keeps its default checkedness equal to the group's default (layout effect removed)" $RG "$RGT" "a default that arrives after mount|unmounted and mounted again|SYNCHRONOUS FormData" "    if (input) input.defaultChecked = groupDefault === value;" "    void input;"
    mutate "RadioGroup: the default checkedness is not rewritten when defaultValue changes" $RG "$RGT" "defaultValue changing after mount" "  }, [inGroup, groupControlled, groupDefault, value]);" "  }, [inGroup, groupControlled, value]);"
    mutate "RadioGroup: the group state is not brought back in line after a reset" $RG "$RGT" "the group state follows the reset" "        if (!event.defaultPrevented) setSelected(defaultValue);" "        void setSelected;"
    mutate "RadioGroup: the default checkedness is written on a controlled group too" $RG "$RGT" "a controlled group leaves the options default checkedness alone" "    if (!inGroup || groupControlled) return;" "    if (!inGroup) return;"
    mutate "RadioGroup: becoming uncontrolled keeps a stale state (the group does not follow the controlled value)" $RG "$RGT" "keeps the LAST controlled value" "  if (controlled && selected !== value) setSelected(value);" "  void setSelected;"
    mutate "RadioGroup: a controlled to uncontrolled switch is never reported" $RG "$RGT" "controlled to uncontrolled: reports once|uncontrolled to controlled: reports once" "    if (wasControlled.current === controlled) return;" "    return;"
    mutate "RadioGroup: a controlled switch is reported every time (no once-per-direction flag)" $RG "$RGT" "reports once per direction under StrictMode" "    if (switchReported.current[direction] || isProduction()) return;" "    if (isProduction()) return;"
    mutate "RadioGroup: a controlled switch is reported in production too" $RG "$RGT" "is silent in production" "    if (switchReported.current[direction] || isProduction()) return;" "    if (switchReported.current[direction]) return;"
    mutate "Input: the shared development report runs every time (no once-per-instance flag)" src/internal/devReport.ts "$INT" "Input id the caller leaves unusable" "    if (message === undefined || reported.current || isProduction()) return;" "    if (message === undefined || isProduction()) return;"
    mutate "Input: the shared development report speaks in production too" src/internal/devReport.ts "$INT" "Input id the caller leaves unusable" "    if (message === undefined || reported.current || isProduction()) return;" "    if (message === undefined || reported.current) return;"
    mutate "RadioGroup: the hint is a live region" $RG "$RGT" "RadioGroup empty name, hint role" "<p id={hintId} className=\"ds-radio-group__hint\">" "<p id={hintId} className=\"ds-radio-group__hint\" role=\"alert\">"
    mutate "RadioGroup: an empty name is taken as the caller's name" $RG "$RGT" "RadioGroup empty name, hint role" "const groupName = name !== undefined && name !== '' ? name : generated;" "const groupName = name ?? generated;"
    mutate "RadioGroup: the selection is not kept by the group (an option that mounts again takes the default back)" $RG "$RGT" "survives a remount" "    if (value === undefined) setSelected(event.target.value);
" "" "{ checked: group.selected === value }" "{ defaultChecked: group.selected === value }"
    mutate "RadioGroup: the group's own selection does not follow the user" $RG "$RGT" "starts from defaultValue and follows the user" "    if (value === undefined) setSelected(event.target.value);
" ""
    mutate "RadioGroup: the group's onChange runs before the option's own" $RG "$RGT" "own onChange runs first" "    onChange?.(event);
    group?.onChange?.(event);
" "    group?.onChange?.(event);
    onChange?.(event);
"
    mutate "RadioGroup: an option keeps a caller's aria-invalid and aria-required" $RG "$RGT" "aria-invalid and aria-required passed to an option" "        aria-invalid={undefined}
        aria-required={undefined}
" ""
    mutate "css: Select pin, Input loses the read-only rule" $INC "$SCT" "each permitted difference from Input is pinned by name" ".ds-input__control[readonly] {
  border-style: dashed;
  background-color: var(--ds-color-surface-sunken);
}

" ""
    mutate "css: Select pin, Input loses the placeholder rule" $INC "$SCT" "each permitted difference from Input is pinned by name" ".ds-input__control::placeholder {
  color: var(--ds-color-text-muted);
}

" ""
    mutate "css: Select pin, Input gains the inline minimum" $INC "$SCT" "each permitted difference from Input is pinned by name" "  inline-size: 100%;
" "  inline-size: 100%;
  min-inline-size: 0;
"
    mutate "css: Select pin, Select loses the inline minimum" $SEC "$SCT" "each permitted difference from Input is pinned by name|may shrink below its longest option" "  inline-size: 100%;
  min-inline-size: 0;
" "  inline-size: 100%;
"
    mutate "css: Textarea pin, Input gains a resize rule" $INC "$TCT" "the one permitted difference from Input is pinned on both sides" "  inline-size: 100%;
" "  inline-size: 100%;
  resize: vertical;
"
    mutate "css: RadioGroup pin, Checkbox loses its label rule" $CBC "$RCT" "the shared part is the WHOLE Checkbox stylesheet" ".ds-checkbox__label {
  min-inline-size: 0;
  overflow-wrap: anywhere;
}

" ""
    rows_away RadioGroup
    # the types: with the legend optional, the nameless group of test/radio-group-types.test.tsx compiles and the typechecker turns RED
    flush_jobs
    tsc_mutant "RadioGroup legend optional (a group with no legend compiles)" "$RG" "  legend: ReactNode;" "  legend?: ReactNode;"
    tsc_mutant "Radio value optional (an option with no value compiles)" "$RG" "  value: string;
    children?: ReactNode;" "  value?: string;
    children?: ReactNode;"
    for dropped in "aria-invalid" "aria-required"; do
      if [[ "$dropped" == aria-invalid ]]; then old=" | 'aria-invalid' | 'aria-required'>"; new=" | 'aria-required'>"; else old=" | 'aria-required'>"; new=">"; fi
      tsc_mutant "RadioGroup option allows $dropped (the group's attribute compiles on an option)" "$RG" "$old" "$new"
    done
    RRT=test/radio-group-readme.test.ts
    mutate "readme: RadioGroup no longer says aria-invalid sits on the group only" README.md "$RRT" "says required is native on the options" "\`aria-invalid\` is written on the GROUP only" "\`aria-invalid\` is written on every option"
    mutate "readme: RadioGroup no longer says why it sets no key handler" README.md "$RRT" "says why it handles no keys" "sets no key handler and no \`tabindex\`" "sets a key handler and a \`tabindex\`"
    mutate "readme: RadioGroup no longer names the pin against Checkbox" README.md "$RRT" "says what is shared with Checkbox" "\`test/radio-group-css.test.ts\` requires" "a test requires"
    mutate "css rule: bare left and right are no longer refused" $CC_ "$CC" "refuses (left|right): 0" "|left|right)\$/;" ")\$/;"
    mutate "css rule: text-align, float and clear values are no longer refused" $CC_ "$CC" "refuses (text-align|float|clear)" "PHYSICAL_VALUE_PROPS.has(prop) && (value === 'left' || value === 'right' || (prop === 'text-align' && VENDOR_SIDE.test(value)))" "false"
    mutate "css rule: a four-value shorthand with a different right and left is no longer refused" $CC_ "$CC" "refuses the shorthand margin" "v.length === 4 && v[1] !== v[3]" "false"
    mutate "css rule: an asymmetric border-radius is no longer refused" $CC_ "$CC" "refuses the shorthand border-radius" "if (asymmetric(h) || asymmetric(v))" "if (false)"
    mutate "css rule: vendor-prefixed alignments are no longer refused" $CC_ "$CC" "refuses the shorthand text-align: -webkit-left" " || (prop === 'text-align' && VENDOR_SIDE.test(value))" ""
    mutate "readme duty: the files' text is no longer compared" $RD "$CR" "the exemption is an identity check" "if (files.get(file) !== text) return false;" "if (false) return false;"
    mutate "readme duty: an extra file in the directory is allowed" $RD "$CR" "the exemption is an identity check" " || example.files.size !== files.size" ""
    # the same rule end to end: a ExampleWidget directory added to the package. The README's own example is exempt, a ExampleWidget that differs by one
    # character is red for its missing section, and each of the two guards (identity, fenced text not counted) is what makes it red
    # (with a guard removed the section test no longer fails; the unit case of that guard in the same file is the one that does).
    divider_run() { # <exact|differs|extra> -> vitest of the README test with a ExampleWidget directory; the result is in dv_out
      local d="$pk/src/components/ExampleWidget" mrc
      mkdir -p "$d"
      python3 -I -B - "$pk/README.md" "$d" "$1" <<'PY'
import os, re, sys
text = open(sys.argv[1], encoding="utf-8").read(); d = sys.argv[2]; variant = sys.argv[3]
for m in re.finditer(r"<!-- file: src/components/ExampleWidget/(\S+) step: \d+ -->\n```\w*\n(.*?)```", text, re.S):
    body = m.group(2)
    if variant == "differs" and m.group(1) == "ExampleWidget.tsx": body = body.replace("ds-example-widget", "ds-example-widge", 1)
    open(os.path.join(d, m.group(1)), "w", encoding="utf-8").write(body)
if variant == "extra": open(os.path.join(d, "extra.ts"), "w", encoding="utf-8").write("export const extra = 1;\n")
PY
      dv_out="$(pm vitest run "$CR")"; mrc=$?
      rm -rf "$d"
      return $mrc
    }
    divider_case_now() { # <name> <differs|extra> <file> <old> <new> : that ExampleWidget is RED unmutated and its section test passes with the guard removed
      local name="$1" variant="$2" file="$pk/$3" mrc
      control_ok "$CR" || { fail "divider: $name: control (unmutated) is not green"; return; }
      divider_run exact && pass "divider: control: the README's own ExampleWidget directory (unchanged, complete) needs no section: GREEN" || fail "divider: control: the README's example was not exempt" "$(grep -E 'FAIL' <<<"$dv_out" | head -n 1 | head -c 200)"
      divider_run "$variant"; mrc=$?
      if [[ $mrc -ne 0 ]] && grep -Eq "(FAIL|×).*ExampleWidget: has its own section" <<<"$dv_out"; then pass "divider: a ExampleWidget directory with $variant and no section is RED"; else fail "divider: a ExampleWidget ($variant) with no section was not red" "$(grep -E 'FAIL|×' <<<"$dv_out" | head -n 1 | head -c 200)"; fi
      cp "$file" "$tmp/orig.bak"
      if ! patch "$file" "$4" "$5" || cmp -s "$file" "$tmp/orig.bak"; then fail "divider: $name: the patch did not apply"; cp "$tmp/orig.bak" "$file"; return; fi
      divider_run "$variant"
      cp "$tmp/orig.bak" "$file"
      # the file's other tests may be red (the unit case of the guard is meant to be): only the section test is the question
      grep -Eq 'Tests +[0-9]+' <<<"$dv_out" && ! grep -Eq "(FAIL|×).*ExampleWidget: has its own section" <<<"$dv_out" && pass "divider: $name: with the guard removed the same ExampleWidget no longer fails its section test (so the guard is what turns it red)" || fail "divider: $name: still red with the guard removed (the guard is not what bites)"
    }
    divider_case() { queue_job divider_case_now "$@"; }
    divider_case "file text no longer compared" differs $RD "if (files.get(file) !== text) return false;" "if (false) return false;"
    divider_case "an extra file allowed" extra $RD " || example.files.size !== files.size" ""
    divider_case "fenced example text counted as documentation" differs test/components-readme.test.ts "const prose = readme.replace(/\`\`\`[\\s\\S]*?\`\`\`/g, '');" "const prose = readme;"
    mutate "idiom: the checkbox group loses its legend" test/fixtures/form-idioms.tsx "$FI" "exposed as a group named by its legend" "      <legend>{legend}</legend>
" ""
    rows_gone_now() { # the rows file of a real component is moved away and back: the rendered suite must notice (control GREEN first)
      local m mrc
      control_ok "$R" || { fail "mutant a component whose rows file is gone: control (unmutated) is not green"; return; }
      mv "$pk/test/rows/Switch.rows.tsx" "$tmp/Switch.rows.away"
      m="$(pm vitest run "$R")"; mrc=$?
      mv "$tmp/Switch.rows.away" "$pk/test/rows/Switch.rows.tsx"
      verdict "a component whose rows file is gone" "$mrc" "$m" "has at least one row"
    }
    rows_gone() { queue_job rows_gone_now "a component whose rows file is gone"; }
    rows_gone
    # the story-coverage test alone (every exported component has a rows file): a rows file moved away must turn IT red, not only the rendered suite
    story_gone_now() {
      local m mrc SC=test/story-coverage.test.ts
      control_ok "$SC" || { fail "mutant a component whose rows file is gone (story coverage): control (unmutated) is not green"; return; }
      mv "$pk/test/rows/Switch.rows.tsx" "$tmp/Switch.rows.story"
      m="$(pm vitest run "$SC")"; mrc=$?
      mv "$tmp/Switch.rows.story" "$pk/test/rows/Switch.rows.tsx"
      verdict "a component whose rows file is gone (story coverage)" "$mrc" "$m" "the real package has no gap"
    }
    queue_job story_gone_now "a component whose rows file is gone (story coverage)"
    # a component directory added by hand: files written, control GREEN first, removed afterwards
    ghost_now() { # <name> <files...> : a Ghost component exported from index.ts
      local name="$1" f d="$pk/src/components/Ghost" idx_bak="$tmp/idx.bak" c m mrc; shift
      control_ok "$G" || { fail "mutant $name: control (unmutated) is not green"; return; }
      cp "$pk/src/index.ts" "$idx_bak"; mkdir -p "$d"
      for f in "$@"; do
        case "$f" in
          tsx) printf "import './Ghost.css';\nexport function Ghost() { return <hr />; }\n" > "$d/Ghost.tsx";;
          css) printf '.ds-ghost { margin: 0; }\n' > "$d/Ghost.css";;
          test) printf '// provenance: candidate; ttl: 2027-06-30; subject: ghost\nexport const ghost = 1;\n' > "$d/Ghost.test.tsx";;
        esac
      done
      printf "export { Ghost } from './components/Ghost/Ghost.tsx';\n" >> "$pk/src/index.ts"
      m="$(pm vitest run "$G")"; mrc=$?
      rm -rf "$pk/src/components/Ghost"; cp "$idx_bak" "$pk/src/index.ts"
      verdict "$name" "$mrc" "$m" "every component directory"
    }
    ghost_rows_now() { # a complete Ghost (tsx, css, test) exported from index.ts, with NO render row: the rendered test must go red
      local d="$pk/src/components/Ghost" idx_bak="$tmp/idx.bak" m mrc
      control_ok "$R" || { fail "mutant a component with no render row: control (unmutated) is not green"; return; }
      cp "$pk/src/index.ts" "$idx_bak"; mkdir -p "$d"
      printf "import './Ghost.css';\nexport function Ghost() { return <hr />; }\n" > "$d/Ghost.tsx"
      printf '.ds-ghost { margin: 0; }\n' > "$d/Ghost.css"
      printf '// provenance: candidate; ttl: 2027-06-30; subject: ghost\nexport const ghost = 1;\n' > "$d/Ghost.test.tsx"
      printf "export { Ghost } from './components/Ghost/Ghost.tsx';\n" >> "$pk/src/index.ts"
      m="$(pm vitest run "$R")"; mrc=$?
      rm -rf "$pk/src/components/Ghost"; cp "$idx_bak" "$pk/src/index.ts"
      verdict "a component exported with no render row" "$mrc" "$m" "has at least one row"
    }
    ghost_rows() { queue_job ghost_rows_now "a component exported with no render row"; }
    ghost() { queue_job ghost_now "$@"; }
    ghost_rows
    ghost "a component exported without a test file" tsx css
    ghost "a component without a stylesheet" tsx test
    # own callbacks: an on* prop whose type differs from the native prop is no longer the component's own, so a Tabs onChange(index)
    # may be left off the list: nothing fails at run time, the typechecker is what turns RED (the clean tree was GREEN above)
    flush_jobs
    tsc_mutant "own callbacks (type-different on* prop is not own)" "$RTS" "([Differs<P[K], Native[K]>] extends [never] ? never : K)" "never"
    # the wrapper helper: with it reduced to plain Omit, the wrapper cases of test/form-types.test.tsx stop compiling
    tsc_mutant "DistributiveOmit (plain Omit)" src/internal/name.ts "T extends unknown ? Omit<T, K> : never" "Omit<T, K>"
    # a type error is RED for the typechecker, and the clean tree was GREEN above
    queue_job tsc_newfile_now "type error in src"
    flush_jobs
    [[ ! -e "$tmp/barrier-missing" ]] && pass "live: lanes: no serial case reached the package while mutants were still queued (the printed order is the written order)" || fail "live: lanes: a serial case ran while mutants were queued (a flush_jobs barrier is missing)"
    # ---- the lane engine itself, each case run through the SAME engine on two lanes (forced, whatever the CPU count) and judged on the captured lines
    probe_leak() { printf 'left behind\n' > "$pk/src/zz-probe-leak.txt"; pass "probe leak"; }
    probe_bar="$tmp/probe-barrier"; mkdir -p "$probe_bar"
    probe_wait() { local k=0; while [[ ! ( -e "$probe_bar/$1.A" && -e "$probe_bar/$1.B" ) && $k -lt 300 ]]; do sleep 0.1; k=$((k + 1)); done; }
    probe_same_file() { # <marker>: write a marker into Button.tsx, wait until BOTH lanes have written theirs (a file barrier, not a sleep), read it back, restore
      local f="$pk/$B" mine="$1" seen
      cp "$f" "$tmp/probe.bak"; printf '// lane marker %s\n' "$mine" >> "$f"
      : > "$probe_bar/wrote.$mine"; probe_wait wrote
      seen="$(grep -c 'lane marker' "$f")"
      : > "$probe_bar/read.$mine"; probe_wait read
      grep -q "lane marker $mine\$" "$f" && [[ "$seen" -eq 1 ]] && pass "probe same file $mine: only my change" || fail "probe same file $mine: saw $seen marker lines"
      cp "$tmp/probe.bak" "$f"
    }
    probe_lanes=2
    queue_job mutate_now "probe: a patch that does not apply" "$B" "$BT" "never" "THIS TEXT IS NOT IN THE FILE" "x"
    flush_jobs capture
    grep -Fq "FAIL mutant probe: a patch that does not apply: the patch did not apply exactly as written" <<<"$cap" && ! grep -q '^ok ' <<<"$cap" \
      && pass "live: lanes: a mutant whose patch does not apply is reported as before (FAIL mutant ...: the patch did not apply exactly as written)" \
      || fail "live: lanes: a patch that does not apply was not reported as before" "$(head -c 200 <<<"$cap")"
    queue_job probe_leak "leak in the first lane"; queue_job probe_leak "leak in the second lane"
    flush_jobs capture
    { grep -Eq "^FAIL harness: lane 0 left its copy of the package dirty .*zz-probe-leak\.txt" <<<"$cap" && grep -Eq "^FAIL harness: lane 1 left its copy of the package dirty .*zz-probe-leak\.txt" <<<"$cap" && [[ $cap_bad -eq 2 && $cap_ok -eq 2 ]]; } \
      && pass "live: lanes: a lane whose copy is left dirty fails the suite, naming the lane and the file (lane 0 and lane 1 both checked)" \
      || fail "live: lanes: a dirty lane was not reported with its lane and file" "$(head -c 240 <<<"$cap")"
    queue_job probe_same_file A; queue_job probe_same_file B
    flush_jobs capture
    { grep -Fq "ok   probe same file A: only my change" <<<"$cap" && grep -Fq "ok   probe same file B: only my change" <<<"$cap" && ! grep -q '^FAIL' <<<"$cap"; } \
      && pass "live: lanes: two mutants on the same file in different lanes do not see each other's change (each lane's copy is its own)" \
      || fail "live: lanes: two lanes saw each other's change on one file" "$(head -c 240 <<<"$cap")"
    probe_lanes=""
    # the final tree is the control tree: everything is green again
    out="$(pm vitest run)" && pass "live: after every mutant was reverted, the whole vitest run is green again" || { cache_controls_ok=0; fail "live: the tree is not clean after the mutants" "$(grep -E 'FAIL' <<<"$out" | head -n 2 | head -c 200)"; }
    echo "mutants: $nred RED with green controls"
  fi
fi
fi

if owns proofs || owns cacheA || owns cacheB; then
# ---- the lane engine's own proofs (hermetic: the engine text is cut out of THIS file and run on a scratch workspace; each proof is judged on the
# engine's real output, then the SAME proof is run against a copy of the engine with ONE guard removed and must go RED)
self="${BASH_SOURCE[0]}"; eng_file="$tmp/engine.sh"; proof_n=0
{ grep -E '^(ok=0; bad=0|pass\(\)|fail\(\)|skip\(\))' "$self"; sed -n '/^# BEGIN lane engine$/,/^# END lane engine$/p' "$self"; } >"$eng_file"
proof_run() { # <engine file> <scenario text>: runs the scenario against a scratch workspace, in a clean environment; $pr_out
  local eng="$1" scen="$2" d
  d="$tmp/proof.$((proof_n += 1))"
  mkdir -p "$d/ws/node_modules/.pnpm" "$d/ws/packages/tokens" "$d/ws/packages/theme" "$d/ws/packages/ui/src" "$d/ws/packages/ui/node_modules/.bin" "$d/t"
  printf '{}\n' >"$d/ws/package.json"; printf '{}\n' >"$d/ws/tsconfig.base.json"; printf 'packages:\n' >"$d/ws/pnpm-workspace.yaml"
  printf 'a\n' >"$d/ws/packages/tokens/t.css"; printf 'b\n' >"$d/ws/packages/theme/h.css"; printf 'x\n' >"$d/ws/packages/ui/src/x.txt"
  printf '#!/bin/sh\n' >"$d/ws/packages/ui/node_modules/.bin/vitest"; ln -s ../../../node_modules/.pnpm "$d/ws/packages/ui/node_modules/dep"
  { printf 'set -uo pipefail\nd=%q; pdir=%q; ws="$d/ws"; pk="$ws/packages/ui"; tmp="$d/t"; lane_n=2; probe_lanes=""; in_lane=""; nred=0\nsource %q\n' "$d" "$d" "$eng"
    printf 'good() { pass "case $1"; }\n%s\nengine_finish; finish_summary; echo "RC=$?"\n' "$scen"; } >"$d/run.sh"
  pr_out="$(cd "$d" && env -i PATH="$PATH" HOME="$d" TMPDIR="$d" bash "$d/run.sh" 2>&1)"
}
eng_mutate() { # <in> <out> <from> <to>: <from> must occur exactly once
  python3 -I -B -c 'import sys
s = open(sys.argv[1]).read()
sys.exit(3) if s.count(sys.argv[3]) != 1 else open(sys.argv[2], "w").write(s.replace(sys.argv[3], sys.argv[4]))' "$@"
}
engine_proof() { # <label> <scenario> <judge function> <from> <to>: control GREEN on the real engine, RED on the engine with <from> replaced by <to>
  local label="$1" scen="$2" judge="$3" mut="$tmp/engine.mut.$proof_n"
  proof_run "$eng_file" "$scen"
  "$judge" || { fail "harness proof: $label: control (the real engine) does not satisfy the proof" "$(head -c 300 <<<"$pr_out" | tr '\n' '|')"; return; }
  eng_mutate "$eng_file" "$mut" "$4" "$5" || { fail "harness proof: $label: the guard text to remove was not found exactly once in the engine"; return; }
  if [[ -n "${7:-}" ]]; then cp "$mut" "$mut.1"; eng_mutate "$mut.1" "$mut" "$6" "$7" || { fail "harness proof: $label: the second guard text to remove was not found exactly once in the engine"; return; }; fi
  proof_run "$mut" "$scen"
  if "$judge"; then fail "harness proof: $label: still green with the guard removed (the proof does not bite)"
  else pass "harness proof: $label (control GREEN, RED with the guard removed)"; fi
}
has() { grep -Fq -- "$1" <<<"$pr_out"; }
hasx() { grep -Fxq -- "$1" <<<"$pr_out"; }
j_died() { has 'FAIL case B printed FAIL first' && has 'FAIL harness: case 2 (B) produced no result: it died before finishing' && hasx '3 ok, 1 failed' && hasx 'RC=1'; }
j_lane() { has 'FAIL harness: lane 0 exited with status 137' && has 'FAIL harness: case 1 (K0) produced no result' && has 'FAIL harness: case 3 (C) produced no result' && ! has 'lane 1 exited' && hasx '2 ok, 3 failed' && hasx 'RC=1'; }
j_stray() { hasx 'ok   noisy' && hasx '2 ok, 0 failed' && hasx 'RC=0' && ! has 'harness'; }
j_late() { hasx 'ok   case B' && has 'FAIL harness: 1 queued case(s) were still waiting at the end of the script' && hasx '2 ok, 1 failed' && hasx 'RC=1'; }
j_count() { has 'FAIL harness: 2 case(s) were queued but 0 result(s) were replayed' && hasx 'RC=1'; }
j_subset() { hasx 'SUBSET RUN (^keep): 1 ok, 0 failed — not a full run' && ! has 'case drop' && hasx 'RC=3'; }
j_leak() { has 'FAIL harness: lane 0 left its copy of the package dirty after queued case 1' && has 'FAIL harness: lane 1 left its copy of the package dirty after queued case 2' && hasx '2 ok, 2 failed' && hasx 'RC=1'; }
j_nm() { has 'FAIL harness: lane 0 left its own node_modules changed after queued case 1 (N)' && ! has 'lane 1 left' && hasx '2 ok, 1 failed' && hasx 'RC=1'; }
j_shared() { has 'FAIL harness: queued case 1 (S) wrote into the shared tokens/theme packages' && hasx 'RC=1'; }
j_same() { hasx 'ok   same file A: only my change' && hasx 'ok   same file B: only my change' && hasx '2 ok, 0 failed' && hasx 'RC=0'; }
j_lanes() { hasx 'LC none=2 v1one=1 v1half=1 v1two=2 v1unl=2 v1acct=1 v2one=1 v2max=2'; }
j_read() { hasx 'RD g1=0:1,2,3,4 g2=2 g3=2 g4=1 g5=2 gone=1'; }
fi
if owns proofs; then
S_DIED='dies() { fail "case $1 printed FAIL first"; echo "$undefined_var_for_the_proof"; }
queue_job good A; queue_job dies B; queue_job good C; queue_job good D; flush_jobs'
S_KILL='killed() { fail "case $1 printed FAIL first"; kill -9 "$BASHPID"; }
queue_job good A; queue_job killed B; queue_job good C; queue_job good D; flush_jobs'
S_LANE='lane_killer() { local me="$BASHPID" lp; lp="$(ps -o ppid= -p "$me" | tr -d " ")"; kill -9 "$lp"; kill -9 "$me"; }
queue_job lane_killer K0; queue_job good B; queue_job good C; queue_job good D; flush_jobs'
S_STRAY='noisy() { echo "COUNTS 5 0 0 0"; echo "@counts 5 0 0 0"; echo "COUNTS 1 1 1 1" >&2; pass "noisy"; }
queue_job noisy N; queue_job good B; flush_jobs'
S_LATE='queue_job good A; flush_jobs; queue_job good B'
S_COUNT='queue_job good A; queue_job good B; queue=(); queue_names=()'
S_SUBSET='DS_UI_SUBSET="^keep"; queue_job good keep1; queue_job good drop1; flush_jobs'
S_LEAK='leak() { printf "x\n" > "$pk/src/zz-leak.txt"; pass "leak"; }
queue_job leak L0; queue_job leak L1; flush_jobs'
S_NM='nmwrite() { printf x > "$pk/node_modules/zz-own.txt"; pass "nmwrite"; }
cachewrite() { mkdir -p "$pk/node_modules/.vite/vitest"; printf x > "$pk/node_modules/.vite/vitest/results.json"; pass "cachewrite"; }
queue_job nmwrite N; queue_job cachewrite C; flush_jobs'
S_SHARED='shw() { printf "zz\n" >> "$ws/packages/tokens/t.css"; pass "shw"; }
queue_job shw S; flush_jobs'
S_SAME='bar_wait() { local k=0; while [[ ! ( -e "$pdir/$1.A" && -e "$pdir/$1.B" ) && $k -lt 300 ]]; do sleep 0.1; k=$((k + 1)); done; }
samefile() { local f="$pk/src/x.txt" mine="$1" seen
  cp "$f" "$tmp/x.bak"; printf "marker %s\n" "$mine" >> "$f"
  : > "$pdir/wrote.$mine"; bar_wait wrote
  seen="$(grep -c marker "$f")"
  : > "$pdir/read.$mine"; bar_wait read
  if grep -q "marker $mine\$" "$f" && [[ "$seen" -eq 1 ]]; then pass "same file $mine: only my change"; else fail "same file $mine: saw $seen marker lines"; fi
  cp "$tmp/x.bak" "$f"; }
queue_job samefile A; queue_job samefile B; flush_jobs'
S_LANES='mk() { mkdir -p "$pdir/cg/$1/$2"; printf "%s\n" "$3" > "$pdir/cg/$1/$2/$4"; printf "%s\n" "$5" > "$pdir/cg/$1/$2/$6"; }
mkdir -p "$pdir/cg/none" "$pdir/cg/v2one" "$pdir/cg/v2max"
mk v1one cpu 100000 cpu.cfs_quota_us 100000 cpu.cfs_period_us
mk v1half cpu 50000 cpu.cfs_quota_us 100000 cpu.cfs_period_us
mk v1two cpu 150000 cpu.cfs_quota_us 100000 cpu.cfs_period_us
mk v1unl cpu -1 cpu.cfs_quota_us 100000 cpu.cfs_period_us
mk v1acct cpu,cpuacct 100000 cpu.cfs_quota_us 100000 cpu.cfs_period_us
printf "100000 100000\n" > "$pdir/cg/v2one/cpu.max"; printf "max 100000\n" > "$pdir/cg/v2max/cpu.max"
lc() { LANE_NPROC=4 LANE_CGROUP_ROOT="$pdir/cg/$1" lane_count; }
echo "LC none=$(lc none) v1one=$(lc v1one) v1half=$(lc v1half) v1two=$(lc v1two) v1unl=$(lc v1unl) v1acct=$(lc v1acct) v2one=$(lc v2one) v2max=$(lc v2max)"'
S_READ='printf "COUNTS 1 2 3 4\n" > "$pdir/g1"; printf "COUNTS 1 2 3 4\nCOUNTS 9 9 9 9\n" > "$pdir/g2"; printf "COUNTS 1 2\n" > "$pdir/g3"; : > "$pdir/g4"; printf "COUNTS 1 2 3 4\n\n" > "$pdir/g5"
r() { c1=-; c2=-; c3=-; c4=-; read_counts "$pdir/$1"; local rc=$?; if [[ $rc -eq 0 ]]; then echo "$rc:$c1,$c2,$c3,$c4"; else echo "$rc"; fi; }
echo "RD g1=$(r g1) g2=$(r g2) g3=$(r g3) g4=$(r g4) g5=$(r g5) gone=$(r gone)"'
engine_proof "a case that prints FAIL and then dies (unbound variable) is counted as a failure of that case" "$S_DIED" j_died '1) _hfail "$mode" "harness: case $((i + 1)) ($nm) produced no result: it died before finishing";;' '1) :;;'
engine_proof "a case killed with SIGKILL is counted as a failure of that case" "$S_KILL" j_died '1) _hfail "$mode" "harness: case $((i + 1)) ($nm) produced no result: it died before finishing";;' '1) :;;'
engine_proof "a lane killed mid-queue fails the suite, naming the lane and every lost case" "$S_LANE" j_lane '[[ $rc -eq 0 ]] || { lane_fail=1; _hfail "$mode" "harness: lane $l exited with status $rc before it finished its queue"; }' ':'
engine_proof "a stray COUNTS / @counts line in a case's output does not change the totals (the counts come from a file the case does not write)" "$S_STRAY" j_stray 'read_counts "$res/$i.cnt"' 'read_counts "$res/$i.out"'
engine_proof "a case queued after the last flush is run by the end-of-script barrier and reported" "$S_LATE" j_late '; flush_jobs; fi' '; fi'
engine_proof "queued cases != replayed results fails loudly with both numbers" "$S_COUNT" j_count '[[ $queued_total -eq $replayed_total ]]' 'true'
engine_proof "a subset run ends with its own final line and a distinct non-zero status (3), never a full pass" "$S_SUBSET" j_subset '    [[ $bad -eq 0 ]] && return 3' '    [[ $bad -eq 0 ]] && return 0'
engine_proof "a dirty lane copy is counted (2 lanes, 2 ok, 2 failed) and not only printed" "$S_LEAK" j_leak 'while IFS= read -r line; do _hfail "$mode" "$line"; done <"$res/$i.dirty"' 'while IFS= read -r line; do echo "FAIL $line"; done <"$res/$i.dirty"'
engine_proof "a write into the lane's own node_modules is caught, a write into the vitest cache is not" "$S_NM" j_nm '"$(nm_sig "$lpk")" != "$nm0"' '0 -eq 1'
engine_proof "a write into the shared tokens/theme is caught after the case that did it, and names it" "$S_SHARED" j_shared '[[ "$s" != "$base" ]]' '[[ 0 -eq 1 ]]'
engine_proof "two lanes that both hold a change on the same file at the same moment (file barrier, no sleep) do not see each other's" "$S_SAME" j_same 'lpk="$tmp/lane$1/packages/ui"' 'lpk="$tmp/lane0/packages/ui"'
engine_proof "lane_count honours a cgroup v1 quota (cpu and cpu,cpuacct), -1 as none, and still the v2 cpu.max" "$S_LANES" j_lanes 'for f in "$root/cpu" "$root/cpu,cpuacct"; do' 'for f in; do'
engine_proof "a result file is exactly one well-formed counts line (missing, empty, doubled, trailing blank, short: refused)" "$S_READ" j_read ']+)\n$'"'" ']+)\n'"'"
fi
if owns cacheA || owns cacheB; then
# ---- the content cache's proofs (same method: a scenario run on the real engine must satisfy its judge, and the SAME scenario on the engine with ONE guard removed must not).
# Each scenario makes several FRESH runs (a subshell, its own scratch) against one cache directory, on a scratch workspace that has a source, a test, tokens, theme and root manifests.
CP='mkdir -p "$pk/test"; printf "t\n" >"$pk/test/y.test.txt"; printf "h\n" >"$d/harness.txt"; cdir="$d/cache"; export DS_UI_CACHE_DIR="$cdir"; TC=tc1
runc() { local n="$1" tc="$2" cases="$3"
  ( tmp="$d/t$n"; mkdir -p "$tmp"; ok=0; bad=0; skipped=0; nred=0; [[ -n "${CC0:-}" ]] && cache_controls_ok=0
    cache_init "$ws" "$d/harness.txt" "$tc"; eval "$cases"; flush_jobs; engine_finish; finish_summary; echo "RC=$?" ); }
C3="queue_job good A; queue_job good B; queue_job good C"
C2="queue_job good A; queue_job good B"
k=1; lane_n=1'
S_CREPLAY="$CP"$'\nrunc 1 "$TC" "$C2"; runc 2 "$TC" "$C2"'
S_CSRC="$CP"$'\nrunc 1 "$TC" "$C2"; printf "y\\n" >"$pk/src/x.txt"; runc 2 "$TC" "$C2"'
S_CTEST="$CP"$'\nrunc 1 "$TC" "$C2"; printf "u\\n" >"$pk/test/y.test.txt"; runc 2 "$TC" "$C2"'
S_CCONF="$CP"$'\nrunc 1 "$TC" "$C2"\nfor f in "$ws/packages/tokens/t.css" "$ws/packages/theme/h.css" "$ws/package.json" "$ws/tsconfig.base.json" "$ws/pnpm-workspace.yaml"; do printf "z\\n" >>"$f"; k=$((k + 1)); runc $k "$TC" "$C2"; done\nprintf "lock\\n" >"$ws/pnpm-lock.yaml"; k=$((k + 1)); runc $k "$TC" "$C2"'
S_CINST="$CP"$'\nprintf "lock1\\n" >"$ws/node_modules/.pnpm/lock.yaml"; runc 1 "$TC" "$C2"\nmkdir "$ws/node_modules/.pnpm/zz@1.0.0"; runc 2 "$TC" "$C2"\nprintf "lock2\\n" >"$ws/node_modules/.pnpm/lock.yaml"; runc 3 "$TC" "$C2"\nrm "$pk/node_modules/dep"; ln -s ../../../node_modules/.pnpm/zz@1.0.0 "$pk/node_modules/dep"; runc 4 "$TC" "$C2"'
S_CHARN="$CP"$'\nrunc 1 "$TC" "$C2"; printf "h2\\n" >"$d/harness.txt"; runc 2 "$TC" "$C2"'
S_CTOOL="$CP"$'\nrunc 1 "$TC" "$C2"; runc 2 tc2 "$C2"'
S_CSTUB="$CP"$'\nmkdir -p "$d/b1" "$d/b2" "$d/b3"\nstub() { printf "#!/bin/sh\\necho %s\\n" "$2" >"$1"; chmod +x "$1"; }\nstub "$d/b1/node" v1; stub "$d/b1/pnpm" p1; stub "$d/b2/node" v2; stub "$d/b2/pnpm" p1; stub "$d/b3/node" v1; stub "$d/b3/pnpm" p2\ne1="$(PATH="$d/b1:$PATH" cache_env_id)"; e2="$(PATH="$d/b2:$PATH" cache_env_id)"; e3="$(PATH="$d/b3:$PATH" cache_env_id)"\nrunc 1 "$e1" "$C2"; runc 2 "$e1" "$C2"; runc 3 "$e2" "$C2"; runc 4 "$e3" "$C2"'
S_CDEF="$CP"$'\nrunc 1 "$TC" "queue_job good A f t RE old new1; queue_job good B f t RE old new"; runc 2 "$TC" "queue_job good A f t RE old new2; queue_job good B f t RE old new"'
S_CPAT="$CP"$'\nrunc 1 "$TC" "queue_job good A f t RE old new; queue_job good B f t RE old new"; runc 2 "$TC" "queue_job good A f t RE2 old new; queue_job good B f t RE old new"'
S_CSWAP="$CP"$'\nrunc 1 "$TC" "$C2"; set -- "$cdir"/*.entry; mv "$1" "$d/swap"; mv "$2" "$1"; mv "$d/swap" "$2"; runc 2 "$TC" "$C2"'
S_CEDIT="$CP"$'\nrunc 1 "$TC" "$C2"; for f in "$cdir"/*.entry; do sed "s/ok   case A/ok   case Z/" "$f" >"$f.new"; mv "$f.new" "$f"; done; runc 2 "$TC" "$C2"'
S_CTRUNC="$CP"$'\nrunc 1 "$TC" "$C3"; set -- "$cdir"/*.entry; : >"$1"; head -c 40 "$2" >"$d/cut"; mv "$d/cut" "$2"; sed "\\$d" "$3" >"$d/cut"; mv "$d/cut" "$3"; runc 2 "$TC" "$C3"'
S_CFAIL="$CP"$'\nbad1() { fail "case $1 fails"; }\nCF="queue_job good A; queue_job bad1 F"\nrunc 1 "$TC" "$CF"; runc 2 "$TC" "$CF"'
S_CKILL="$CP"$'\n( tmp="$d/t1"; mkdir -p "$tmp"; ok=0; bad=0; skipped=0; nred=0; cache_init "$ws" "$d/harness.txt" "$TC"; eval "$C2"; flush_jobs; kill -9 "$BASHPID" ); echo "KILLED"\nrunc 2 "$TC" "$C2"'
S_CHBAD="$CP"$'\nlane_n=2\nlane_killer() { local me="$BASHPID" lp; lp="$(ps -o ppid= -p "$me" | tr -d " ")"; kill -9 "$lp"; kill -9 "$me"; }\nrunc 1 "$TC" "queue_job lane_killer K0; queue_job good B; queue_job good C; queue_job good D"; runc 2 "$TC" "queue_job good B; queue_job good C; queue_job good D"'
S_CDIRTY="$CP"$'\nleak() { printf "x\\n" >"$pk/src/zz-leak.txt"; pass "leak"; }\nrunc 1 "$TC" "queue_job leak L0; queue_job good B; queue_job good C"; rm -f "$pk/src/zz-leak.txt"; runc 2 "$TC" "queue_job good B; queue_job good C"'
S_CCTL="$CP"$'\nCC0=1 runc 1 "$TC" "$C2"; runc 2 "$TC" "$C2"'
S_CUNSET="$CP"$'\nunset DS_UI_CACHE_DIR; export HOME="$d"; runc 1 "$TC" "$C2"; runc 2 "$TC" "$C2"\necho "ENTRIES=$(find "$d" -name "*.entry" | wc -l | tr -d " ")"; [[ -e "$cdir" ]] && echo "DIR=1" || echo "DIR=0"'
S_CSUB="$CP"$'\nrunc 1 "$TC" "queue_job good keep1; queue_job good drop1"\no2="$( export DS_UI_SUBSET="^keep" DS_UI_HARNESS_DEV=1; runc 2 "$TC" "queue_job good keep1; queue_job good drop1" )"; echo "$o2"\necho "SUBSET_HITS=$(grep -c cached <<<"$o2")"\no3="$( export DS_UI_HARNESS_DEV=1; runc 3 "$TC" "queue_job good keep1; queue_job good drop1" )"; echo "$o3"\necho "DEV_HITS=$(grep -c cached <<<"$o3")"\no4="$( export DS_UI_CACHE_DIR="$d/cache2" DS_UI_SUBSET="^keep" DS_UI_HARNESS_DEV=1; runc 4 "$TC" "queue_job good keep1; queue_job good drop1" )"; echo "$o4"\n[[ -e "$d/cache2" ]] && echo "SUBSET_WROTE=1" || echo "SUBSET_WROTE=0"'
cnt() { grep -cxF -- "$1" <<<"$pr_out"; }
j_c_replay() { hasx 'cache: 0 replayed from cache, 2 ran' && hasx 'cache: 2 replayed from cache, 0 ran' && hasx 'ok   case A [cached]' && hasx 'ok   case B [cached]' && [[ "$(cnt '2 ok, 0 failed')" -eq 2 && "$(cnt 'RC=0')" -eq 2 ]]; }
j_c_rerun2() { [[ "$(cnt 'cache: 0 replayed from cache, 2 ran')" -eq 2 && "$(cnt '2 ok, 0 failed')" -eq 2 ]] && ! has '[cached]'; }
j_c_rerun7() { [[ "$(cnt 'cache: 0 replayed from cache, 2 ran')" -eq 7 && "$(cnt '2 ok, 0 failed')" -eq 7 ]] && ! has '[cached]'; }
j_c_rerun4() { [[ "$(cnt 'cache: 0 replayed from cache, 2 ran')" -eq 4 && "$(cnt '2 ok, 0 failed')" -eq 4 ]] && ! has '[cached]'; }
j_c_tool() { [[ "$(cnt 'cache: 0 replayed from cache, 2 ran')" -eq 3 && "$(cnt 'cache: 2 replayed from cache, 0 ran')" -eq 1 && "$(cnt '2 ok, 0 failed')" -eq 4 ]]; }
j_c_def() { hasx 'cache: 0 replayed from cache, 2 ran' && hasx 'cache: 1 replayed from cache, 1 ran' && hasx 'ok   case A' && hasx 'ok   case B [cached]' && ! has 'case A [cached]'; }
j_c_miss2() { [[ "$(cnt 'cache: 0 replayed from cache, 2 ran')" -eq 2 && "$(cnt '2 ok, 0 failed')" -eq 2 ]] && ! has '[cached]'; }
j_c_edit() { hasx 'cache: 1 replayed from cache, 1 ran' && hasx 'ok   case A' && hasx 'ok   case B [cached]' && ! has 'case Z'; }
j_c_trunc() { [[ "$(cnt 'cache: 0 replayed from cache, 3 ran')" -eq 2 && "$(cnt '3 ok, 0 failed')" -eq 2 ]] && ! has '[cached]' && ! has 'forged'; }
j_c_fail() { [[ "$(cnt 'FAIL case F fails')" -eq 2 && "$(cnt '1 ok, 1 failed')" -eq 2 && "$(cnt 'RC=1')" -eq 2 ]] && ! has 'F fails [cached]'; }
j_c_kill() { hasx 'KILLED' && [[ "$(cnt 'cache: 0 replayed from cache, 2 ran')" -eq 1 && "$(cnt '2 ok, 0 failed')" -eq 1 ]] && ! has '[cached]'; }
j_c_dirty() { hasx 'cache: 0 replayed from cache, 2 ran' && hasx '2 ok, 0 failed' && ! has '[cached]'; }
j_c_hbad() { hasx 'cache: 0 replayed from cache, 3 ran' && hasx '3 ok, 0 failed' && ! has '[cached]'; }
j_c_unset() { hasx 'ENTRIES=0' && hasx 'DIR=0' && ! has 'cache:' && ! has '[cached]' && [[ "$(cnt '2 ok, 0 failed')" -eq 2 ]]; }
j_c_subset() { hasx 'SUBSET_HITS=0' && hasx 'DEV_HITS=0' && hasx 'SUBSET_WROTE=0' && has 'cache: off' && [[ "$(cnt 'SUBSET RUN (^keep): 1 ok, 0 failed — not a full run')" -eq 2 && "$(cnt '2 ok, 0 failed')" -eq 2 ]]; }

if owns cacheA; then
engine_proof "a second run on identical content replays every cacheable case, runs none, and ends with the same counts as the first" "$S_CREPLAY" j_c_replay '[[ -e "$res/$i.hit" ]] || todo+=("$i"); done' 'todo+=("$i"); done'
engine_proof "one byte changed in a source file: no case is replayed (the tree is in the key)" "$S_CSRC" j_c_rerun2 'dns[:] = sorted(d for d in dns if d != "node_modules")' 'dns[:] = sorted(d for d in dns if d not in ("node_modules", "src"))'
engine_proof "one byte changed in a test file: no case is replayed" "$S_CTEST" j_c_rerun2 'dns[:] = sorted(d for d in dns if d != "node_modules")' 'dns[:] = sorted(d for d in dns if d not in ("node_modules", "test"))'
engine_proof "one byte changed in the tokens, the theme, a root manifest or the workspace file, or a lockfile added: no case is replayed (the CONTENT is in the key, not the names)" "$S_CCONF" j_c_rerun7 'sha(open(p, "rb").read())' '""'
engine_proof "a changed store listing in the install: no case is replayed" "$S_CINST" j_c_rerun4 'h.update(repr(sorted(os.listdir(pn)) if os.path.isdir(pn) else None).encode())' 'h.update(b"")'
engine_proof "a changed store lockfile in the install: no case is replayed" "$S_CINST" j_c_rerun4 'h.update(sha(open(lk, "rb").read()).encode() if os.path.isfile(lk) else b"nolock")' 'h.update(b"")'
engine_proof "a changed link target in a package's own node_modules: no case is replayed" "$S_CINST" j_c_rerun4 'h.update(repr((n, links(os.path.join(pk, n, "node_modules")))).encode())' 'pass'
engine_proof "a changed harness text: no case is replayed (the whole script is in the key)" "$S_CHARN" j_c_rerun2 'sha(open(script, "rb").read()), ' '"", '
engine_proof "a changed toolchain text (node, pnpm, OS ...): no case is replayed" "$S_CTOOL" j_c_rerun2 'sha(open(envfile, "rb").read()), ' '"", '
engine_proof "a different pnpm version (as cache_env_id reads it) is a different key, an equal one is the same key" "$S_CSTUB" j_c_tool "printf 'pnpm %s\n' \"\$(pnpm -v 2>&1)\"" "printf 'pnpm\n'"
engine_proof "a different node version (as cache_env_id reads it) is a different key" "$S_CSTUB" j_c_tool "printf 'node %s\n' \"\$(node -p" "printf 'node %s\n' \"\$(true"
fi
if owns cacheB; then
engine_proof "a changed replacement text re-runs that mutant only (the rest of the definition is the same)" "$S_CDEF" j_c_def 'key = sha(base.encode() + b"\0" + e); keys.append(key)' 'key = sha(base.encode()); keys.append(key)'
engine_proof "a changed expected-RED pattern re-runs that mutant only" "$S_CPAT" j_c_def 'key = sha(base.encode() + b"\0" + e); keys.append(key)' 'key = sha(base.encode()); keys.append(key)'
engine_proof "an entry moved under another key's name is a miss, never a pass" "$S_CSWAP" j_c_miss2 ' or ls[1] != "key " + key' ''
engine_proof "an entry edited to say something else (its checksum no longer holds) is a miss" "$S_CEDIT" j_c_edit '    if tail != "sum " + sha(enc(body)) + "\n": return None' '    pass'
engine_proof "an empty, a truncated and a headless entry are misses, not passes" "$S_CTRUNC" j_c_trunc '            if r is None: continue' '            if r is None: r = ((1, 0, 0, 0), ["ok   forged"])'
engine_proof "a failing case is never cached: it fails the second run too (both guards removed: the shape check and the counted-failure check)" "$S_CFAIL" j_c_fail '    return c is not None and c[1] == 0 and c[2] == 0 and len(lines) == c[0] and c[3] <= c[0] and all(l.startswith("ok   ") and "\r" not in l for l in lines)' '    return c is not None' '[[ $cr -eq 0 && $c2 -eq 0 && $c3 -eq 0 && $lane_fail -eq 0 && ! -f "$res/$i.dirty" ]] &&' '[[ $cr -eq 0 && $lane_fail -eq 0 ]] &&'
engine_proof "a run killed before its end leaves no entry that a later run trusts (entries are written at the end only)" "$S_CKILL" j_c_kill $'  queue=(); queue_names=(); queue_groups=()\n}\nassign_lanes() {' $'  queue=(); queue_names=(); queue_groups=()\n  [[ $use_cache -eq 1 ]] && python3 -I -B "$tmp/cache.py" store "$cache_dir" "$tmp/cache.pending" >/dev/null 2>&1\n}\nassign_lanes() {'
engine_proof "a run with a harness failure (a lane's copy left dirty by one case) writes nothing, not even the verdicts of the clean cases" "$S_CDIRTY" j_c_dirty '[[ $harness_bad -eq 0 && $cache_controls_ok -eq 1 && -s "$tmp/cache.pending" ]]' '[[ $cache_controls_ok -eq 1 && -s "$tmp/cache.pending" ]]'
engine_proof "a run in which a lane died writes nothing (both guards removed: the lane flag and the harness-failure count)" "$S_CHBAD" j_c_hbad '[[ $harness_bad -eq 0 && $cache_controls_ok -eq 1 && -s "$tmp/cache.pending" ]]' '[[ $cache_controls_ok -eq 1 && -s "$tmp/cache.pending" ]]' '[[ $cr -eq 0 && $c2 -eq 0 && $c3 -eq 0 && $lane_fail -eq 0 && ! -f "$res/$i.dirty" ]] &&' '[[ $cr -eq 0 && $c2 -eq 0 && $c3 -eq 0 && ! -f "$res/$i.dirty" ]] &&'
engine_proof "a run whose controls were not green writes nothing" "$S_CCTL" j_c_rerun2 '[[ $harness_bad -eq 0 && $cache_controls_ok -eq 1 && -s "$tmp/cache.pending" ]]' '[[ $harness_bad -eq 0 && -s "$tmp/cache.pending" ]]'
engine_proof "with DS_UI_CACHE_DIR unset nothing is written anywhere (no entry, no directory, no cache line)" "$S_CUNSET" j_c_unset '  [[ -n "${DS_UI_CACHE_DIR:-}" ]] || return 0' '  DS_UI_CACHE_DIR="${DS_UI_CACHE_DIR:-$HOME/.ds-ui-cache}"'
engine_proof "a subset run and a harness-development run neither read nor write the cache" "$S_CSUB" j_c_subset 'if [[ -n "${DS_UI_SUBSET:-}" || "${DS_UI_HARNESS_DEV:-}" == 1 ]]; then cache_note=' 'if false; then cache_note='
S_CGROUP="$CP"$'\nlane_n=2\nmutate_now() { pass "m $1 lane $in_lane"; }\nqueue_job mutate_now X1 f tX; queue_job mutate_now X2 f tX; queue_job mutate_now Y1 f tY; queue_job mutate_now X3 f tX; queue_job mutate_now Y2 f tY; queue_job mutate_now Y3 f tY; queue_job mutate_now X4 f tX; flush_jobs'
j_group() { local x y; x="$(grep -o '^ok   m X[0-9] lane [0-9]' <<<"$pr_out" | awk '{print $5}' | sort -u | tr '\n' ',')"; y="$(grep -o '^ok   m Y[0-9] lane [0-9]' <<<"$pr_out" | awk '{print $5}' | sort -u | tr '\n' ',')"; [[ "$x" =~ ^[01],$ && "$y" =~ ^[01],$ && "$x" != "$y" ]] && hasx '7 ok, 0 failed'; }
engine_proof "cases that share a test set run in one lane (so that set's control runs once), and different sets use different lanes" "$S_CGROUP" j_group 'grp="${queue_groups[${todo[k]}]}"; found=-1' 'grp="u${todo[k]}"; found=-1'
fi
fi
if owns proofs; then
# every queue_job call names its case (a subset selects on the name, a harness failure quotes it)
nameless_calls() { grep -cE 'queue_job +[A-Za-z_][A-Za-z0-9_]*( *[;}]| *$)' "$1"; }
printf '    ghost_rows() { queue_%s ghost_rows_now; }\n' job >"$tmp/nameless.txt"
[[ "$(nameless_calls "$self")" -eq 0 && "$(nameless_calls "$tmp/nameless.txt")" -eq 1 ]] \
  && pass "harness proof: every queue_job call passes a name (control: a nameless call is counted, none in this file)" \
  || fail "harness proof: a queue_job call has no name" "$(grep -nE 'queue_job +[A-Za-z_][A-Za-z0-9_]*( *[;}]| *$)' "$self" | head -n 2 | head -c 200)"
fi
# ---- part identity: the part is the letter in the invoked file name; the environment never selects one; a misnamed copy is refused
if owns static; then
  pid="$tmp/pid"; mkdir -p "$pid"; cp "$shd"/ds-ui-selftest.sh "$shd"/ds-ui-[bc]-selftest.sh "$pid/"
  want_of() { local g r s="part=$1"; for g in $REGION_LIST; do for r in $PART_OWNS; do [[ "${r%%:*}" == "$1" && "+${r#*:}+" == *"+$g+"* ]] && s+=" $g"; done; done; printf '%s' "$s"; }
  part_of() { env DS_UI_PART="$2" PART="$2" bash "$1" --part-cases 2>/dev/null; }
  pid_bad=""
  [[ "$(part_of "$pid/ds-ui-selftest.sh" b)" == "$(want_of a)" && "$(part_of "$pid/ds-ui-selftest.sh" c)" == "$(want_of a)" ]] || pid_bad="main file with DS_UI_PART/PART exported did not run exactly part a"
  [[ -z "$pid_bad" ]] && pass "part identity: this file run with another part's letter exported still runs exactly part a" || fail "part identity: $pid_bad"
  pid_bad=""
  for pl in b c; do [[ "$(part_of "$pid/ds-ui-$pl-selftest.sh" a)" == "$(want_of "$pl")" ]] || pid_bad="$pid_bad wrapper-$pl-with-a-exported"; done
  [[ -z "$pid_bad" ]] && pass "part identity: every wrapper (b, c) with part a exported runs exactly its own letter" || fail "part identity: did not run its own part:$pid_bad"
  sed 's|^\. |PART=b; . |' "$pid/ds-ui-c-selftest.sh" >"$pid/lie.new"
  if cmp -s "$pid/ds-ui-c-selftest.sh" "$pid/lie.new"; then fail "part identity: the lying-wrapper fixture did not change the wrapper"
  else mv "$pid/lie.new" "$pid/ds-ui-c-selftest.sh"
    [[ "$(env bash "$pid/ds-ui-c-selftest.sh" --part-cases 2>/dev/null)" == "$(want_of c)" ]] && pass "part identity: a wrapper that sets PART=b itself still runs as c (the file name wins)" || fail "part identity: a wrapper c that sets PART=b ran something else than part c"; fi
  pid_bad=""
  cp "$shd/ds-ui-b-selftest.sh" "$pid/ds-ui-x-selftest.sh"; bash "$pid/ds-ui-x-selftest.sh" --part-cases >/dev/null 2>&1; [[ $? -eq 2 ]] || pid_bad="$pid_bad wrapper-as-x"
  cp "$shd/ds-ui-b-selftest.sh" "$pid/other.sh"; bash "$pid/other.sh" --part-cases >/dev/null 2>&1; [[ $? -eq 2 ]] || pid_bad="$pid_bad wrapper-as-other.sh"
  cp "$shd/ds-ui-selftest.sh" "$pid/ds-ui-b-selftest.sh"; bash "$pid/ds-ui-b-selftest.sh" --part-cases >/dev/null 2>&1; [[ $? -eq 2 ]] || pid_bad="$pid_bad main-as-b"
  [[ -z "$pid_bad" ]] && pass "part identity: a wrapper under another name and the main file under a part's name are refused (exit 2)" || fail "part identity: not refused:$pid_bad"
fi
engine_finish
pins_check
# identity, checked in EVERY part with code independent of the derivation above: the letter the invoked file name spells, read by sed (FAIL-only, adds no case)
exp_part="$(printf '%s' "${0##*/}" | sed -n -e 's/^ds-ui-\([bc]\)-selftest\.sh$/\1/p' -e 's/^ds-ui-selftest\.sh$/a/p')"
[[ -n "$exp_part" && "$exp_part" == "$PART" ]] || fail "part identity: the invoked file '${0##*/}' spells part '${exp_part:-none}', this run is part '$PART'"
show_part=1
finish_summary
exit $?
