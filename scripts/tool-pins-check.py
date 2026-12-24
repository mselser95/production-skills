#!/usr/bin/env python3
"""tool-pins-check.py -- the tool pins of this repo (versions pinned by sha256 or lockfile) must not rot unseen.

benchmarks/tool-pins.tsv is the REGISTRY of every tool pin: tool, version, pinned_on, file, line, source,
waiver_until, waiver_reason (tab separated, `#` comments). DETECTORS below say where each pin lives in the code.
  1. Drift: a pin the code carries that the registry lacks FAILs; a registry row the code does not carry FAILs; a detector
     that matches nothing FAILs (a check of nothing); a duplicate row FAILs.  The line column is informational (a drift of it
     is reported, never a FAIL): the (tool, version, file) triple is the identity.
  2. Age (today - pinned_on): > 90 days WARN (exit 0, a ::warning:: annotation under GitHub Actions); > 180 days FAIL.
     A row may carry a DATED WAIVER (waiver_until + reason): honoured while today <= waiver_until, a FAIL once it expires (even
     for a young pin) or when it has no reason.  A pin dated in the future FAILs (a typo must not read as fresh).
The clock is INJECTED: --today YYYY-MM-DD, else TOOL_PINS_TODAY, else `date -u +%F` (the forward-clock shim moves that one).
No network, no git: pinned_on is recorded in the registry when the pin is raised (git log of the line, see the header of the TSV).
Exit 0 clean (WARNs allowed) | 1 findings | 2 usage / unreadable input.
provenance: candidate (ttl 2027-06-30) -- pinning: false; 90 and 180 days are the hypothesis (a scanner or linter half a year old misses
the rules and advisories published since).
"""
import argparse, datetime, os, re, subprocess, sys

V = r"(\d+\.\d+\.\d+)"
# (tool, file, regex with ONE group = the version, source of truth). Every pin of the tools of the table lives in one of these files.
DETECTORS = [
    ("gitleaks", ".github/workflows/pr.yaml", r"gitleaks_" + V + r"_linux_x64\.tar\.gz", "release archive, sha256-verified"),
    ("gitleaks", "prod-new/template/.github/workflows/pr.yaml", r"gitleaks/v8@v" + V, "go install, Go sum database"),
    ("gitleaks", "prod-new/template/.github/workflows/ci.yaml", r"gitleaks/v8@v" + V, "go install, Go sum database"),
    ("actionlint", ".github/workflows/pr.yaml", r"actionlint_" + V + r"_linux_amd64", "release archive, sha256-verified"),
    ("actionlint", "prod-new/template/scripts/actionlint-fitness.sh", r"^PIN=" + V, "PIN= (the version source of truth)"),
    ("actionlint", "prod-new/template/.github/workflows/pr.yaml", r"actionlint@v" + V, "go install, Go sum database"),
    ("actionlint", "Makefile", r"actionlint@v" + V, "install hint of the actionlint target"),
    ("shellcheck", ".github/workflows/pr.yaml", r"^\s*ver=v" + V + r"$", "release archive, sha256-verified"),
    ("pnpm", ".github/workflows/pr.yaml", r"^\s*ver=" + V + r"$", "release binary, sha256-verified"),
    ("promtool", ".github/workflows/pr.yaml", r"^\s*pt_ver=" + V + r"$", "release tarball, sha256-verified"),
    ("pnpm", "prod-new/modules/monorepo-root/package.json", r'"packageManager":\s*"pnpm@' + V, "packageManager field"),
    ("grype", "prod-new/template/scripts/vuln-scan.sh", r"^GRYPE_VERSION=" + V, "GRYPE_VERSION + GRYPE_SHA256"),
    ("syft", "prod-new/template/scripts/vuln-scan.sh", r"^SYFT_VERSION=" + V, "SYFT_VERSION + SYFT_SHA256"),
    ("grype-db", "scripts/grype-db.pin", r"^GRYPE_DB_BUILT=(\d{4}-\d{2}-\d{2})", "GRYPE_DB_BUILT of the pinned DB archive (own 7/30-day check: grype-db-age.sh)"),
    ("uv", "prod-new/modules/service-python/template/ci/uv-requirements.txt", r"^uv==" + V, "hash-pinned requirement"),
    ("uv", "prod-new/modules/infra-ansible/infra/ansible/ci/uv-requirements.txt", r"^uv==" + V, "hash-pinned requirement"),
    ("PyYAML", "ci/pyyaml-requirements.txt", r"^PyYAML==" + V, "hash-pinned requirement"),
    ("buildkit", ".github/workflows/pr.yaml", r"pull-pinned-image\.sh moby/buildkit:buildx-stable-1@(sha256:[0-9a-f]{64})", "pull-pinned-image.sh arg that pre-pulls buildkit for setup-buildx, by digest"),
    ("buildkit", "prod-new/template/.github/workflows/build-attest.yaml", r"mirror\.gcr\.io/moby/buildkit:buildx-stable-1@(sha256:[0-9a-f]{64})", "image= driver-opt of setup-buildx, by digest"),
    ("go", "prod-new/template/go.mod", r"^go " + V + r"$", "go directive of the template module"),
    ("go-archive", "scripts/go-toolchain-install.sh", r"^GO_VERSION=" + V, "GO_VERSION + GO_SHA256 of the go.dev linux-amd64 archive (sha256-verified on every run)"),
]
COLS = ["tool", "version", "pinned_on", "file", "line", "source", "waiver_until", "waiver_reason"]
DATE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
WARN_DAYS, FAIL_DAYS = 90, 180


def day(s):
    return datetime.date.fromisoformat(s) if DATE.match(s or "") else None


def detect(root):
    """-> ({(tool, version, file): line}, [finding])"""
    found, bad = {}, []
    for tool, rel, rx, _src in DETECTORS:
        try:
            lines = open(os.path.join(root, rel), encoding="utf-8").read().split("\n")
        except OSError:
            bad.append("%s: %s is unreadable or missing (detector of %s)" % (rel, rel, tool)); continue
        hits = 0
        for n, text in enumerate(lines, 1):
            for m in re.finditer(rx, text):
                hits += 1
                found.setdefault((tool, m.group(1), rel), n)
        if not hits:
            bad.append("%s: no %s pin found (the detector matches nothing: a check of nothing)" % (rel, tool))
    return found, bad


def load(path):
    rows, bad = [], []
    try:
        raw = open(path, encoding="utf-8").read().split("\n")
    except OSError as e:
        return None, ["cannot read registry %s: %s" % (path, e)]
    for n, text in enumerate(raw, 1):
        if not text.strip() or text.startswith("#"):
            continue
        f = text.split("\t")
        if len(f) < 6 or len(f) > 8:
            bad.append("%s:%d: %d columns, want 6 to 8 (%s)" % (path, n, len(f), ", ".join(COLS))); continue
        f += [""] * (8 - len(f))
        rows.append(dict(zip(COLS, f), n=n))
    return rows, bad


def main(argv):
    ap = argparse.ArgumentParser(prog="tool-pins-check.py")
    here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    ap.add_argument("--root", default=here)
    ap.add_argument("--registry", default=None)
    ap.add_argument("--today", default=os.environ.get("TOOL_PINS_TODAY", ""))
    a = ap.parse_args(argv)
    reg = a.registry or os.path.join(a.root, "benchmarks", "tool-pins.tsv")
    today_s = a.today or subprocess.run(["date", "-u", "+%F"], capture_output=True, text=True).stdout.strip()  # `date`, which the forward-clock shim moves
    today = day(today_s)
    if today is None:
        print("tool-pins-check: bad --today %r" % today_s, file=sys.stderr); return 2
    rows, bad = load(reg)
    if rows is None:
        print("tool-pins-check: " + bad[0], file=sys.stderr); return 2
    found, dbad = detect(a.root)
    fails, warns, notes = list(bad) + dbad, [], []
    seen = {}
    for r in rows:
        key = (r["tool"], r["version"], r["file"])
        where = "%s:%d" % (os.path.relpath(reg, a.root) if reg.startswith(a.root) else reg, r["n"])
        if key in seen:
            fails.append("%s: duplicate row for %s %s in %s (first at line %d)" % (where, *key, seen[key])); continue
        seen[key] = r["n"]
        if key not in found:
            fails.append("%s: registry row %s %s in %s has no code pin (the pin moved or was removed: raise or drop the row)" % (where, *key)); continue
        if str(found[key]) != r["line"]:
            notes.append("note: %s %s: registry says %s:%s, the code has it at line %d (informational)" % (key[0], key[1], key[2], r["line"], found[key]))
        pinned = day(r["pinned_on"])
        if pinned is None:
            fails.append("%s: pinned_on %r is not YYYY-MM-DD" % (where, r["pinned_on"])); continue
        age = (today - pinned).days
        wu, wr = r["waiver_until"], r["waiver_reason"].strip()
        waived = False
        if wu or wr:
            wd = day(wu)
            if wd is None:
                fails.append("%s: waiver_until %r is not YYYY-MM-DD" % (where, wu)); continue
            if not wr:
                fails.append("%s: %s %s carries a waiver with no reason" % (where, r["tool"], r["version"])); continue
            if today > wd:
                fails.append("%s: the waiver of %s %s expired %s (%d days ago): raise the pin or renew the waiver with a reason" % (where, r["tool"], r["version"], wu, (today - wd).days)); continue
            waived = True
        if age < 0:
            fails.append("%s: %s %s pinned_on %s is in the future at %s" % (where, r["tool"], r["version"], r["pinned_on"], today_s))
        elif waived:
            notes.append("WAIVED %s %s is %d days old until %s: %s" % (r["tool"], r["version"], age, wu, wr))
        elif age > FAIL_DAYS:
            fails.append("%s: %s %s pinned %s is %d days old at %s (limit %d): raise the pin (version AND sha256), or waive it with a dated reason" % (where, r["tool"], r["version"], r["pinned_on"], age, today_s, FAIL_DAYS))
        elif age > WARN_DAYS:
            warns.append("WARN %s %s pinned %s is %d days old at %s (warn over %d, fail over %d): %s" % (r["tool"], r["version"], r["pinned_on"], age, today_s, WARN_DAYS, FAIL_DAYS, r["file"]))
    for key, n in sorted(found.items()):
        if key not in seen:
            fails.append("%s:%d: code pin %s %s has no row in %s (add it: tool, version, pinned_on, file, line, source)" % (key[2], n, key[0], key[1], os.path.basename(reg)))
    for w in warns:
        print(w)
        if os.environ.get("GITHUB_ACTIONS"):
            print("::warning::" + w)
    for n in notes:
        print(n)
    for f in fails:
        print("FAIL " + f, file=sys.stderr)
    if fails:
        print("tool-pins-check: FAIL %d finding(s) over %d registry rows / %d code pins" % (len(fails), len(rows), len(found)), file=sys.stderr)
        return 1
    ages = [(today - day(r["pinned_on"])).days for r in rows]
    print("ok tool-pins: %d pins, registry and code agree; oldest %d days (warn over %d, fail over %d), %d warn" % (len(rows), max(ages) if ages else 0, WARN_DAYS, FAIL_DAYS, len(warns)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
