#!/usr/bin/env bash
# write-symlink-selftest.sh -- CWE-59 on the two --write helpers (scripts/counts.py, scripts/template-digest.sh).
#   An output path (README.md, docs/counts.json, prod-new/TEMPLATE-DIGEST) that is a symlink, or has a symlinked
#   parent inside the repo, is REFUSED with a non-zero exit and the symlink target's bytes are unchanged; a normal
#   write succeeds, is atomic (no temp left) and keeps the file mode. Each check is proven by a mutated copy of the
#   helper (the check removed) that the same fixture turns RED. Ends with "N ok".
# provenance: derived -- security review debt CWE-59 (task p475); no ratified clause, candidate lane in spirit: pinning: false
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/../.."
tmp="$(mktemp -d "${TMPDIR:-/tmp}/write-symlink.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
ok=0 bad=0
pass() { ok=$((ok + 1)); }
fail() { printf 'FAIL %s\n' "$1"; bad=$((bad + 1)); }
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

mkc() { # a counts tree under $1, helper copy $2 used by the caller
  local d="$1"
  mkdir -p "$d/prod-a" "$d/scripts" "$d/docs"
  : > "$d/prod-a/SKILL.md"
  printf 'GATES=(\n  "one|echo 1"\n)\n' > "$d/scripts/evidence-record.sh"
  printf 'S: <!-- counts:skills -->0<!-- /counts -->\n' > "$d/README.md"
}
mkd() { # a digest tree under $1 with the real helper (or $2 as the helper)
  local d="$1" h="${2:-$repo/scripts/template-digest.sh}"
  mkdir -p "$d/scripts" "$d/prod-new/template/scripts"
  cp "$h" "$d/scripts/template-digest.sh"
  printf 'VENDORED=(\n  scripts/a.sh\n)\n' > "$d/prod-new/template/scripts/stamp-template-provenance.sh"
  printf 'echo a\n' > "$d/prod-new/template/scripts/a.sh"
}
cnt() { python3 -I -B "$1" --write --root "$2" 2>&1; }
dig() { (cd "$1" && bash scripts/template-digest.sh --write 2>&1); }

# mutated copies: each removes exactly one guard
python3 - "$repo/scripts/counts.py" "$tmp" <<'PY'
import sys,re
s=open(sys.argv[1]).read(); t=sys.argv[2]
# m1: no symlink check on the path or its parents
m=s.replace('os.path.islink(cur)','False').replace('os.path.islink(path)','False').replace('real_parent != real_root and not','False and')
open(t+'/counts-nosym.py','w').write(m)
# m2: plain open instead of temp + replace
m=s.replace('os.replace(tmp, path)','open(path, "w").write(open(tmp).read()); os.unlink(tmp)')
open(t+'/counts-noreplace.py','w').write(m)
# m3: mode not preserved
m=s.replace('os.chmod(tmp, mode)','pass')
open(t+'/counts-nomode.py','w').write(m)
# m4: no outside-root refusal
m=s.replace('real_parent != real_root and not','False and').replace('os.path.islink(cur)','False').replace('os.path.islink(path)','False')
open(t+'/counts-noout.py','w').write(m)
# m5: no directory refusal
m=s.replace('os.path.isdir(path)','False')
open(t+'/counts-nodir.py','w').write(m)
PY
sed 's/\[\[ -L "\$acc" \]\]/false/' "$repo/scripts/template-digest.sh" > "$tmp/dig-nosym.sh"
sed 's/chmod "\$want_mode"/true/' "$repo/scripts/template-digest.sh" > "$tmp/dig-nomode.sh"
sed 's/\[\[ -d "\$DIGEST_FILE" \]\]/false/' "$repo/scripts/template-digest.sh" > "$tmp/dig-nodir.sh"
for m in counts-nosym.py counts-noreplace.py counts-nomode.py counts-noout.py counts-nodir.py dig-nosym.sh dig-nomode.sh dig-nodir.sh; do [[ -s "$tmp/$m" ]] || fail "mutant $m not built"; done
cmp -s "$tmp/dig-nosym.sh" "$repo/scripts/template-digest.sh" && fail "dig-nosym mutant identical"
cmp -s "$tmp/dig-nomode.sh" "$repo/scripts/template-digest.sh" && fail "dig-nomode mutant identical"
cmp -s "$tmp/dig-nodir.sh" "$repo/scripts/template-digest.sh" && fail "dig-nodir mutant identical"
for f in counts-noout counts-nodir; do cmp -s "$tmp/$f.py" "$repo/scripts/counts.py" && fail "$f mutant identical"; done

# ---- counts.py
# 1 symlinked README to an outside file: refused, target unchanged
d="$tmp/c1"; mkc "$d"; printf 'VICTIM <!-- counts:skills -->0<!-- /counts -->\n' > "$tmp/victim1"; cp "$tmp/victim1" "$tmp/victim1.orig"; rm "$d/README.md"; ln -s "$tmp/victim1" "$d/README.md"
out="$(cnt "$repo/scripts/counts.py" "$d")"; rc=$?
[[ $rc -ne 0 && "$out" == *symlink* && "$(cat "$tmp/victim1")" == "$(cat "$tmp/victim1.orig")" ]] && pass || fail "counts: symlinked README not refused cleanly rc=$rc $out"
# 2 symlinked counts.json to an outside file
d="$tmp/c2"; mkc "$d"; printf 'VICTIM\n' > "$tmp/victim2"; ln -s "$tmp/victim2" "$d/docs/counts.json"
out="$(cnt "$repo/scripts/counts.py" "$d")"; rc=$?
[[ $rc -ne 0 && "$out" == *symlink* && "$(cat "$tmp/victim2")" == VICTIM ]] && pass || fail "counts: symlinked counts.json not refused rc=$rc $out"
# 3 symlinked parent dir (docs -> outside dir)
d="$tmp/c3"; mkc "$d"; rmdir "$d/docs"; mkdir "$tmp/outdocs"; ln -s "$tmp/outdocs" "$d/docs"
out="$(cnt "$repo/scripts/counts.py" "$d")"; rc=$?
[[ $rc -ne 0 && "$out" == *symlink* && -z "$(ls "$tmp/outdocs")" ]] && pass || fail "counts: symlinked parent not refused rc=$rc $out"
# 4 normal write: output as before, mode kept, no temp left
d="$tmp/c4"; mkc "$d"; : > "$d/docs/counts.json"; chmod 640 "$d/docs/counts.json"; chmod 600 "$d/README.md"
out="$(cnt "$repo/scripts/counts.py" "$d")"; rc=$?
[[ $rc -eq 0 && "$out" == *"wrote 1 region"* ]] && grep -q 'counts:skills -->1<!-- /counts' "$d/README.md" && grep -q '"skills": 1' "$d/docs/counts.json" && pass || fail "counts: normal write wrong rc=$rc $out"
[[ "$(mode_of "$d/docs/counts.json")" == 640 && "$(mode_of "$d/README.md")" == 600 ]] && pass || fail "counts: mode not preserved"
[[ "$(find "$d" -type f | wc -l | tr -d ' ')" == 4 ]] && pass || fail "counts: temp file left behind"
# 5 mutations, one per check, each RED on its fixture
d="$tmp/m1"; mkc "$d"; printf 'V <!-- counts:skills -->0<!-- /counts -->\n' > "$tmp/mv1"; rm "$d/README.md"; ln -s "$tmp/mv1" "$d/README.md"
cnt "$tmp/counts-nosym.py" "$d" >/dev/null; [[ ! -L "$d/README.md" ]] && pass || fail "mutant counts-nosym stayed GREEN (symlink)"
d="$tmp/m2"; mkc "$d"; rmdir "$d/docs"; mkdir "$tmp/mo2"; ln -s "$tmp/mo2" "$d/docs"
cnt "$tmp/counts-nosym.py" "$d" >/dev/null; [[ -n "$(ls "$tmp/mo2")" ]] && pass || fail "mutant counts-nosym stayed GREEN (parent)"
d="$tmp/m3"; mkc "$d"; : > "$d/docs/counts.json"; ln "$d/docs/counts.json" "$tmp/hl3"
cnt "$tmp/counts-noreplace.py" "$d" >/dev/null; [[ -s "$tmp/hl3" ]] && pass || fail "mutant counts-noreplace stayed GREEN (not atomic)"
d="$tmp/m4"; mkc "$d"; : > "$d/docs/counts.json"; chmod 640 "$d/docs/counts.json"
cnt "$tmp/counts-nomode.py" "$d" >/dev/null; [[ "$(mode_of "$d/docs/counts.json")" != 640 ]] && pass || fail "mutant counts-nomode stayed GREEN"

# 6a outside-root --readme through a symlinked dir: refused, outside file unchanged
outro() { # $1 tree, prints rc/out; README lives outside via link
  mkdir -p "$tmp/outro-$2"; printf 'OUT <!-- counts:skills -->0<!-- /counts -->\n' > "$tmp/outro-$2/README.md"; ln -s "$tmp/outro-$2" "$1-link"
  python3 -I -B "$3" --write --root "$1" --readme "$1-link/README.md" 2>&1
}
d="$tmp/c5"; mkc "$d"; out="$(outro "$d" 5 "$repo/scripts/counts.py")"; rc=$?
[[ $rc -eq 2 && "$(cat "$tmp/outro-5/README.md")" == 'OUT <!-- counts:skills -->0<!-- /counts -->' ]] && pass || fail "counts: outside-root readme not refused rc=$rc $out"
# 6b outside-root --json through a symlinked dir
d="$tmp/c6"; mkc "$d"; mkdir "$tmp/outj"; ln -s "$tmp/outj" "$d-jl"
out="$(python3 -I -B "$repo/scripts/counts.py" --write --root "$d" --json "$d-jl/counts.json" 2>&1)"; rc=$?
[[ $rc -eq 2 && -z "$(ls "$tmp/outj")" ]] && pass || fail "counts: outside-root json not refused rc=$rc $out"
# 6c directory destinations: counts.py (--json) rc 2, nothing dropped inside
d="$tmp/c7"; mkc "$d"; mkdir "$d/docs/counts.json"
out="$(cnt "$repo/scripts/counts.py" "$d")"; rc=$?
[[ $rc -eq 2 && "$out" == *directory* && -z "$(ls "$d/docs/counts.json")" ]] && pass || fail "counts: directory destination not refused rc=$rc $out"
# 6d mutants: noout writes outside; nodir loses the clean message
d="$tmp/m5"; mkc "$d"; out="$(outro "$d" m5 "$tmp/counts-noout.py")"
grep -q 'counts:skills -->1' "$tmp/outro-m5/README.md" && pass || fail "mutant counts-noout stayed GREEN"
d="$tmp/m6"; mkc "$d"; mkdir "$d/docs/counts.json"; out="$(cnt "$tmp/counts-nodir.py" "$d")"
[[ "$out" != *"is a directory"* ]] && pass || fail "mutant counts-nodir stayed GREEN"

# ---- template-digest.sh
# 6 symlinked digest file
d="$tmp/d1"; mkd "$d"; printf 'VICTIM\n' > "$tmp/dv1"; ln -s "$tmp/dv1" "$d/prod-new/TEMPLATE-DIGEST"
out="$(dig "$d")"; rc=$?
[[ $rc -ne 0 && "$out" == *symlink* && "$(cat "$tmp/dv1")" == VICTIM ]] && pass || fail "digest: symlinked file not refused rc=$rc $out"
# 7 symlinked parent (prod-new -> copy elsewhere)
d="$tmp/d2"; mkd "$d"; mv "$d/prod-new" "$tmp/d2-real"; ln -s "$tmp/d2-real" "$d/prod-new"
out="$(dig "$d")"; rc=$?
[[ $rc -ne 0 && "$out" == *symlink* && ! -e "$tmp/d2-real/TEMPLATE-DIGEST" ]] && pass || fail "digest: symlinked parent not refused rc=$rc $out"
# 8 normal write, mode kept, no temp
d="$tmp/d3"; mkd "$d"; : > "$d/prod-new/TEMPLATE-DIGEST"; chmod 640 "$d/prod-new/TEMPLATE-DIGEST"
out="$(dig "$d")"; rc=$?
[[ $rc -eq 0 ]] && grep -q '^digest: [0-9a-f]\{64\}$' "$d/prod-new/TEMPLATE-DIGEST" && grep -q '^files: 1$' "$d/prod-new/TEMPLATE-DIGEST" && pass || fail "digest: normal write wrong rc=$rc $out"
[[ "$(mode_of "$d/prod-new/TEMPLATE-DIGEST")" == 640 ]] && pass || fail "digest: mode not preserved"
[[ "$(find "$d/prod-new" -maxdepth 1 -name 'TEMPLATE-DIGEST*' | wc -l | tr -d ' ')" == 1 ]] && pass || fail "digest: temp left behind"
# 9 mutations
d="$tmp/dm1"; mkd "$d" "$tmp/dig-nosym.sh"; printf 'VICTIM\n' > "$tmp/dmv1"; ln -s "$tmp/dmv1" "$d/prod-new/TEMPLATE-DIGEST"
dig "$d" >/dev/null; [[ ! -L "$d/prod-new/TEMPLATE-DIGEST" ]] && pass || fail "mutant dig-nosym stayed GREEN (symlink)"
d="$tmp/dm2"; mkd "$d" "$tmp/dig-nosym.sh"; mv "$d/prod-new" "$tmp/dm2-real"; ln -s "$tmp/dm2-real" "$d/prod-new"
dig "$d" >/dev/null; [[ -e "$tmp/dm2-real/TEMPLATE-DIGEST" ]] && pass || fail "mutant dig-nosym stayed GREEN (parent)"
d="$tmp/dm3"; mkd "$d" "$tmp/dig-nomode.sh"; : > "$d/prod-new/TEMPLATE-DIGEST"; chmod 640 "$d/prod-new/TEMPLATE-DIGEST"
dig "$d" >/dev/null; [[ "$(mode_of "$d/prod-new/TEMPLATE-DIGEST")" != 640 ]] && pass || fail "mutant dig-nomode stayed GREEN"

# 10 directory destination: refused rc 2, nothing dropped inside
d="$tmp/d4"; mkd "$d"; mkdir "$d/prod-new/TEMPLATE-DIGEST"
out="$(dig "$d")"; rc=$?
[[ $rc -eq 2 && "$out" == *directory* && -z "$(ls "$d/prod-new/TEMPLATE-DIGEST")" ]] && pass || fail "digest: directory destination not refused rc=$rc $out"
d="$tmp/dm4"; mkd "$d" "$tmp/dig-nodir.sh"; mkdir "$d/prod-new/TEMPLATE-DIGEST"
dig "$d" >/dev/null; [[ -n "$(ls "$d/prod-new/TEMPLATE-DIGEST")" ]] && pass || fail "mutant dig-nodir stayed GREEN"

if (( bad )); then printf '%d ok, %d FAILED\n' "$ok" "$bad"; exit 1; fi
printf '%d ok\n' "$ok"
