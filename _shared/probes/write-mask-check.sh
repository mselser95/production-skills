#!/usr/bin/env bash
# write-mask-check.sh -- did a diff touch what the write-mask protects?
#
# WHY. The agent hard rules (AGENTS.md; prod-implement RULE EXISTING-TESTS and RULE WAIVER; agents/prod-implementer.md
# WRITE-MASK) say an implementer never edits ratified invariants, CI configuration, registries, or an existing test.
# Until this probe those were prompts: a diff that broke them failed nothing. This reads the DIFF, not the agent's
# report, and names each path that broke the rule.
#
# WHERE THE MASK LIVES (one source, not a second one): the `do_not_touch:` list of the task's resolved context
# (_shared/formats/resolved-context.md), the file prod-spec writes at $PROD_CONTEXT_DIR/resolved-context.yaml. This
# probe only reads it. Existing tests are protected by classification (the TEST_PATTERNS below), because no list names
# them: a test file that exists at BASE may not be modified, deleted, or renamed away; a NEW test file is allowed.
#
# USAGE
#   write-mask-check.sh [--context FILE | --mask GLOB ...] --base REF [--head REF]     (head defaults to HEAD)
#   git diff --name-status BASE HEAD | write-mask-check.sh [--context FILE | --mask GLOB ...] --diff-stdin
#     stdin lines are `git diff --name-status` rows (TAB separated; R/C rows are read as delete + add).
#   --context defaults to "$PROD_CONTEXT_DIR/resolved-context.yaml". --mask GLOB (repeatable) replaces the context file.
#   Globs: `**` crosses `/`, `*` and `?` do not; a trailing `/` means the whole directory.
#
# OVERRIDE (narrowest form). Only the human or orchestrator who runs this check sets it, in the CHECK'S environment, never a
# commit trailer or a file in the diff (the agent writes those, so they would waive themselves):
#   WRITE_MASK_OVERRIDE='glob[,glob...]'  WRITE_MASK_APPROVER='<who reviewed it>'
# It waives ONLY changed paths matching one of those globs, each one names itself in a `NOTICE override` line (approver
# and glob), which the evidence record keeps; every other masked path still fails. An override with no approver, or
# one that matches nothing in the diff, is refused (exit 2): a waiver that waives nothing is a typo, not a decision.
#
# Exit: 0 no protected path changed (or only overridden ones, with NOTICE) | 1 violated, each path named
#       | 2 refused: no mask, unfilled slot, empty diff, bad ref, bad override -- nothing was checked
set -uo pipefail

PY=$(cat <<'PYEOF'
import os, re, subprocess, sys

TEST_PATTERNS = [  # an EXISTING file matching one of these is a test
    r'(^|/)(tests?|__tests__|spec)/',
    r'(^|/)test_[^/]*\.py$', r'_test\.(go|py|rs|c|cc|cpp)$', r'(^|/)[^/]*\.(test|spec)\.[A-Za-z0-9]+$',
    r'-selftest\.(sh|py)$', r'(^|/)[^/]*Tests?\.(java|kt|cs|swift)$',
]

def die(msg, rc=2):
    print(f"write-mask-check: {msg}", file=sys.stderr); sys.exit(rc)

def glob_re(g):
    g = g.strip()
    if g.endswith('/'): g += '**'
    out, i = '', 0
    while i < len(g):
        if g.startswith('**/', i): out += '(?:.*/)?'; i += 3
        elif g.startswith('**', i): out += '.*'; i += 2
        elif g[i] == '*': out += '[^/]*'; i += 1
        elif g[i] == '?': out += '[^/]'; i += 1
        else: out += re.escape(g[i]); i += 1
    return re.compile('^' + out + '$')

def read_context(path):
    try: lines = open(path, encoding='utf-8').read().splitlines()
    except OSError as e: die(f"cannot read context {path}: {e}")
    items, on, found = [], False, False
    for ln in lines:
        s = re.sub(r'(^|\s)#.*$', '', ln).rstrip()
        m = re.match(r'^\s*do_not_touch:\s*(.*)$', s)
        if m:
            on, found = True, True
            items += [x for x in re.split(r'\s*,\s*', m.group(1).strip().strip('[]')) if x]
            continue
        if on:
            m = re.match(r'^\s*-\s+(.+)$', s)
            if m: items.append(m.group(1).strip())
            elif s.strip(): on = False
    if not found: die(f"{path} has no do_not_touch: block; no mask, nothing checked")
    items = [i.strip('`"\' ') for i in items]
    for i in items:
        if '<' in i or '>' in i: die(f"{path}: do_not_touch holds an unfilled slot '{i}'")
    if not items: die(f"{path}: do_not_touch is empty; an empty mask protects nothing")
    return items

def main(argv):
    ctx, masks, base, head, stdin = os.environ.get('PROD_CONTEXT_DIR', ''), [], None, 'HEAD', False
    ctx = os.path.join(ctx, 'resolved-context.yaml') if ctx else ''
    a = argv[:]
    while a:
        k = a.pop(0)
        if k == '--diff-stdin': stdin = True; continue
        if k not in ('--context', '--mask', '--base', '--head') or not a: die(f"usage: bad argument '{k}' (see header)")
        v = a.pop(0)
        if k == '--context': ctx = v; masks = []
        elif k == '--mask': masks.append(v)
        elif k == '--base': base = v
        else: head = v
    if not masks:
        if not ctx: die("no mask: pass --context FILE or --mask GLOB, or set PROD_CONTEXT_DIR")
        masks = read_context(ctx)
    rows = []
    if stdin:
        data = sys.stdin.read()
    else:
        if not base: die("give --base REF (or --diff-stdin)")
        r = subprocess.run(['git', 'diff', '--name-status', '--no-renames', '-z', base, head], capture_output=True)
        if r.returncode != 0: die("git diff failed: " + r.stderr.decode(errors='replace').strip())
        parts = r.stdout.decode(errors='surrogateescape').split('\0')
        data = ''.join(f"{parts[i]}\t{parts[i+1]}\n" for i in range(0, len(parts) - 1, 2))
        # existing-at-base test of a path: only paths changed matter, and base is the truth for "existing"
    for ln in data.splitlines():
        if not ln.strip(): continue
        f = ln.split('\t')
        st = f[0][:1]
        if st in 'RC' and len(f) >= 3:
            if st == 'R': rows.append(('D', f[1]))
            rows.append(('A', f[2]))
        elif len(f) >= 2: rows.append((st, f[1]))
        else: die(f"unreadable diff row: {ln!r}")
    if not rows: die("the diff is empty: nothing was checked, which is not a pass")
    mre = [(g, glob_re(g)) for g in masks]
    testre = [re.compile(p) for p in TEST_PATTERNS]
    viol = []  # (status, path, why)
    for st, p in rows:
        hit = next((g for g, r in mre if r.match(p)), None)
        if hit: viol.append((st, p, f"masked by do_not_touch '{hit}'"))
        elif st in 'MDT' and any(t.search(p) for t in testre):
            viol.append((st, p, "existing test " + {'M': 'modified', 'D': 'deleted', 'T': 'type-changed'}[st]))
    ov = [g.strip() for g in os.environ.get('WRITE_MASK_OVERRIDE', '').split(',') if g.strip()]
    who = os.environ.get('WRITE_MASK_APPROVER', '').strip()
    notices = []
    if ov:
        if not who: die("WRITE_MASK_OVERRIDE is set without WRITE_MASK_APPROVER: an unnamed waiver is refused")
        ore = [(g, glob_re(g)) for g in ov]
        used, rest = set(), []
        for st, p, why in viol:
            g = next((g for g, r in ore if r.match(p)), None)
            if g: used.add(g); notices.append(f"NOTICE override: {p} ({why}) waived by '{g}', approver {who}")
            else: rest.append((st, p, why))
        if not used: die("WRITE_MASK_OVERRIDE matches no violating path in this diff: refused (a waiver that waives nothing is a typo)")
        viol = rest
    for n in notices: print(n)
    for st, p, why in viol: print(f"VIOLATION {st} {p}: {why}")
    if viol:
        print(f"write-mask-check: FAIL ({len(viol)} protected path(s) changed; an implementer bails with blocked_on: tcb:<artifact> or existing-test)")
        return 1
    print(f"write-mask-check: ok ({len(rows)} changed path(s), none protected" + (f", {len(notices)} overridden" if notices else "") + ")")
    return 0

sys.exit(main(sys.argv[1:]))
PYEOF
)
command -v python3 >/dev/null 2>&1 || { echo "write-mask-check: python3 not found; nothing checked" >&2; exit 2; }
exec python3 -I -c "$PY" "$@"
