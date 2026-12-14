#!/usr/bin/env bash
# tool-install-integrity-fitness.sh -- FAIL on a CI tool install whose integrity nothing checks.
#
# WHY. Every tool a pipeline installs at run time runs with the job's token and secrets, so
# how it is fetched is part of the build's trust base. GitHub's "Security hardening for GitHub
# Actions" and OpenSSF Scorecard's Pinned-Dependencies check both ask for the same thing: a
# dependency is named by a content hash, or by a registry that checks one for you (Go's module
# sum database, pip's --require-hashes), never by "whatever the server returns today". See
# notes/fronts/security-ci-tool-integrity.md in the production-skills repo.
#
# RULES (one finding each; a finding is a file:line and the rule name):
#   curl-pipe-shell      curl/wget output piped to a shell, or run through `sh -c "$(curl ..)"`,
#                        `bash <(curl ..)`, `source <(..)`: a script of unknown content, run
#                        unread. Pinning the URL to a commit does not make it verified.
#   pip-no-hashes        `pip install`, `python -m pip install`, `uv pip install`, `pipx install`
#                        without --require-hashes (or PIP_REQUIRE_HASHES) on the command: pip then
#                        takes whatever the index serves for the version, including a re-upload.
#   archive-no-checksum  a downloaded archive or binary (curl/wget/gh release download to a file,
#                        an archive URL, or a release asset) that is not followed, BEFORE it is
#                        unpacked or run, by `sha256sum -c` / `shasum -a 256 -c` against a value
#                        written in the repo. Piping the download straight into tar or unzip can
#                        never be verified and is always a finding.
#   go-install-unpinned  `go install|run pkg@latest|master|main|HEAD`: a moving target (a pinned
#                        @vX.Y.Z is checked against the module sum database, which is fine).
#
# ALLOWLIST. A line `<path-glob><TAB><rule><TAB><reason>` in tool-install-integrity-allowlist.tsv
# (or --allowlist FILE) excuses ONE rule on the files matching the glob. The reason is required
# and a line without one FAILs the gate: an excuse nobody wrote down is not an excuse.
#
# HONEST SCOPE. A line-oriented text pass, not a shell parser: continuation lines are joined,
# comment lines dropped, and a checksum counts when it appears after the download in the same
# workflow step (a YAML list item) or within 12 logical lines in a script or Makefile, and
# before the first use (tar, unzip, dpkg, install, chmod +x, sh) of it. It does not prove the
# sha256 value is the right one, that the checksum command's exit status reaches `set -e`, or
# that a downloaded file is what the checksum line names. `go install` and `apt-get` rely on
# the sum database and the distribution's signed index; those are not re-proved here.
#
#   tool-install-integrity-fitness.sh                    scan .github/workflows, Makefile, *.mk, scripts/*.sh
#   tool-install-integrity-fitness.sh [--allowlist F] path [...]   files, or dirs (*.y*ml, Makefile, *.mk, *.sh)
set -euo pipefail

allow=""
paths=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --allowlist) allow="${2:?--allowlist needs a file}"; shift 2 ;;
    *) paths+=("$1"); shift ;;
  esac
done

files=()
add_dir() {
  local d=$1 f
  for f in "$d"/*.yaml "$d"/*.yml "$d"/Makefile "$d"/*.mk "$d"/*.sh; do
    [[ -f "$f" ]] && files+=("$f")
  done
  return 0
}
if [[ ${#paths[@]} -eq 0 ]]; then
  [[ -d .github/workflows ]] && add_dir .github/workflows
  for f in Makefile *.mk; do [[ -f "$f" ]] && files+=("$f"); done
  [[ -d scripts ]] && for f in scripts/*.sh; do [[ -f "$f" ]] && files+=("$f"); done
  [[ -z "$allow" && -f tool-install-integrity-allowlist.tsv ]] && allow=tool-install-integrity-allowlist.tsv
else
  for p in ${paths[@]+"${paths[@]}"}; do
    if [[ -d "$p" ]]; then add_dir "$p"; elif [[ -f "$p" ]]; then files+=("$p"); fi
  done
fi
if [[ ${#files[@]} -eq 0 ]]; then
  printf 'tool-install-integrity-fitness: no workflow, Makefile or script found -- a scan of nothing is not a clean scan.\n' >&2
  exit 1
fi

if [[ -n "$allow" && ! -f "$allow" ]]; then
  printf 'tool-install-integrity-fitness: allowlist %s does not exist\n' "$allow" >&2; exit 1
fi
rules=" curl-pipe-shell pip-no-hashes archive-no-checksum go-install-unpinned "
allow_globs=(); allow_rules=()
if [[ -n "$allow" ]]; then
  n=0
  while IFS=$'\t' read -r g r why || [[ -n "${g:-}" ]]; do
    n=$((n + 1))
    [[ -z "${g// /}" || "$g" == \#* ]] && continue
    if [[ -z "${r:-}" || "$rules" != *" $r "* || -z "${why// /}" ]]; then
      printf 'tool-install-integrity-fitness: %s:%d: an allowlist line needs <glob><TAB><rule><TAB><reason> with a known rule and a non-empty reason\n' "$allow" "$n" >&2
      exit 1
    fi
    allow_globs+=("$g"); allow_rules+=("$r")
  done <"$allow"
fi

findings=$(awk '
function fire(rule, ln, text) {
  printf "FINDING %s %s:%d: %s\n", rule, last, ln, text
}
function flush(   i, j, w, wtext, cpos, upos, fpos, lim, endj, t, lo, isfetch, ismut) {
  for (i = 1; i <= n; i++) {
    t = L[i]; lo = tolower(t)
    # an echo/printf of advice is not a command: blank its quoted strings (the rest of the
    # line, `echo hi; curl x | sh`, is still judged)
    if (lo ~ /^[ \t]*(echo|printf)[ \t]/ || lo ~ /(^|[;&|({])[ \t]*(echo|printf)[ \t]/) {
      gsub(/"[^"]*"/, "\"\"", lo); gsub(/\047[^\047]*\047/, "\047\047", lo)
    }
    # curl-pipe-shell
    if (lo ~ /(curl|wget)/) {
      if (lo ~ /(curl|wget)[^|]*\|[ \t]*(sudo[ \t]+[^|]*[ \t])?(env[ \t]+[^|]*[ \t])?(\/usr\/bin\/|\/bin\/)?(ba|z|da|k)?sh([ \t;&)]|$)/ \
       || lo ~ /(ba|z|da|k)?sh[ \t]+-[a-z]*c[ \t]+["\047]?\$\([ \t]*(curl|wget)/ \
       || lo ~ /(^|[ \t;&|(])(source|\.|bash|sh|zsh|eval)[ \t]+["\047]?(<\(|\$\()[ \t]*(curl|wget)/ \
       || lo ~ /(^|[ \t;&|(])(sudo[ \t]+)?(ba|z|da|k)?sh[ \t]+<\([ \t]*(curl|wget)/)
        fire("curl-pipe-shell", N[i], t)
    }
    # pip-no-hashes (command position only: an echo of advice is not an install)
    if (lo ~ /(^|[;&|({]|then|do|else|run:|sudo|-)[ \t]*((python[0-9.]*|py)[ \t]+-m[ \t]+pip[0-9.]*|pip[0-9.]*|uv[ \t]+pip|pipx)[ \t]+install([ \t]|$)/ \
        && lo !~ /--require-hashes/ && lo !~ /pip_require_hashes/)
      fire("pip-no-hashes", N[i], t)
    # go-install-unpinned
    if (lo ~ /(^|[;&|({]|then|do|else|run:|-|retry\.sh)[ \t]*go[ \t]+(install|run)[ \t]+[^ \t]+@(latest|master|main|head)([ \t;&|)"\047]|$)/ \
)
      fire("go-install-unpinned", N[i], t)
    # archive-no-checksum: a download to a file, an archive URL, a release asset
    isfetch = 0
    if (lo ~ /(^|[^a-z0-9_.-])(curl|wget)([ \t]|$)/) {
      if (lo ~ /releases\/download|\/archive\/|\.(tar\.(gz|xz|bz2|zst)|tgz|zip|deb|rpm|whl|appimage|dmg|pkg|msi|exe|jar)([^a-z0-9]|$)/) isfetch = 1
      else if (lo ~ /[ \t](-o|-O|--output|--remote-name)([ \t=]|$)/ && lo !~ /-o[ \t]+\/dev\/null/ && lo !~ /[ \t]-o[ \t]+-([ \t]|$)/ && lo ~ /https?:\/\/[a-z0-9]/ && lo !~ /https?:\/\/(127\.0\.0\.1|localhost|\[::1\])/) isfetch = 1
    }
    if (lo ~ /gh[ \t]+release[ \t]+download/) isfetch = 1
    if (!isfetch) continue
    if (lo ~ /(curl|wget)[^|]*\|[ \t]*(sudo[ \t]+[^|]*[ \t])?(tar|unzip|gunzip|bunzip2|xz|7z|dpkg|bsdtar)([ \t]|$)/) {
      fire("archive-no-checksum", N[i], t " (piped into an extractor: it cannot be verified)")
      continue
    }
    # window: this step (yaml) or the next 12 logical lines
    endj = n
    if (!isyaml && i + 12 < n) endj = i + 12
    wtext = ""
    for (j = i; j <= endj; j++) {
      if (isyaml && j > i && S[j] != S[i]) break
      wtext = wtext "\n" L[j]
    }
    w = tolower(wtext)
    cpos = 0
    if (match(w, /(sha256sum|shasum[ \t]+(-[a-z0-9]+[ \t]+)*256)[^\n]*[ \t](-c|--check)([ \t]|$)/)) cpos = RSTART
    if (!cpos && match(w, /(sha256sum|shasum[ \t]+(-[a-z0-9]+[ \t]+)*256)[ \t]+(-[a-z0-9]+[ \t]+)*(-c|--check)([ \t]|$)/)) cpos = RSTART
    # first use of the file after the fetch command word
    fpos = index(w, "curl"); if (!fpos) fpos = index(w, "wget"); if (!fpos) fpos = index(w, "gh release")
    upos = 0
    lim = substr(w, fpos + 1)
    if (match(lim, /(^|[;&|( \t\n])(sudo[ \t]+)?(tar|unzip|gunzip|bunzip2|xz|7z|dpkg|rpm|bsdtar|chmod[ \t]+[+a-z0-9]*x|install|bash|sh|zsh|python3?|pip3?[ \t]+install)[ \t]/)) {
      upos = fpos + RSTART
      # `curl`s own -o NAME is not a use; neither is the checksum command itself
    }
    if (cpos == 0) fire("archive-no-checksum", N[i], t " (no sha256 verification after the download)")
    else if (upos > 0 && upos < cpos) fire("archive-no-checksum", N[i], t " (used before it is verified)")
  }
  n = 0
}
FNR == 1 {
  if (FILENAME != last && last != "") flush()
  last = FILENAME; n = 0; step = 0; pend = ""; pendln = 0
  isyaml = (FILENAME ~ /\.ya?ml$/)
}
{
  line = $0
  if (pend == "" && line ~ /^[ \t]*#/) next
  if (pend == "" && isyaml && line ~ /^[ \t]*-[ \t]+[A-Za-z_-]+:/) step++
  if (pend == "") pendln = FNR
  cont = (line ~ /\\[ \t]*$/)
  sub(/\\[ \t]*$/, "", line)
  pend = (pend == "" ? line : pend " " line)
  if (cont) next
  n++; L[n] = pend; N[n] = pendln; S[n] = step
  pend = ""
}
END { flush() }
' ${files[@]+"${files[@]}"})

# apply the allowlist
bad=0
out=""
while IFS= read -r line; do
  [[ -z "$line" ]] && continue
  rule=${line#FINDING }; rule=${rule%% *}
  loc=${line#FINDING $rule }; file=${loc%%:*}
  skip=0
  for i in "${!allow_globs[@]}"; do
    # shellcheck disable=SC2254
    case "$file" in ${allow_globs[i]}) [[ "${allow_rules[i]}" == "$rule" ]] && skip=1 ;; esac
  done
  [[ $skip -eq 1 ]] && continue
  out+="$line"$'\n'; bad=$((bad + 1))
done <<<"$findings"

if [[ $bad -gt 0 ]]; then
  printf '%s' "$out" >&2
  printf 'tool-install-integrity-fitness: FAIL -- %d unverified tool install(s) in %d file(s) scanned. Pin a sha256 and verify it before use, use go install @vX, pip --require-hashes; see notes/fronts/security-ci-tool-integrity.md.\n' "$bad" "${#files[@]}" >&2
  exit 1
fi
printf 'tool-install-integrity-fitness: clean -- %d file(s) scanned, every tool install verified or on the Go sum database.\n' "${#files[@]}"
