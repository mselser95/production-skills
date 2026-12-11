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
#   git diff --name-status --no-renames -z BASE HEAD | write-mask-check.sh [--context FILE | --mask GLOB ...] --diff-stdin
#     stdin MUST be NUL-separated (-z) and goes through the same parser as the git mode; anything else is exit 2.
#     R/C rows are read as delete + add. Stdin mode checks mask entries against --base (default HEAD).
#   --context defaults to "$PROD_CONTEXT_DIR/resolved-context.yaml". --mask GLOB (repeatable) replaces the context file.
#   Globs: `**` crosses `/`, `*` and `?` do not; a trailing `/` means the whole directory; an entry with no glob
#   character protects the path and everything under it. An entry must be path-glob shaped (no whitespace, parentheses,
#   quotes, '..') AND match a path in the BASE tree, else exit 2: prose or a typo would silently protect nothing. A path
#   that does not exist yet is declared with a trailing `!new` (e.g. `registries/new.yaml!new`).
#   The context may add `test_globs:` (extra existing-test globs); a `languages:` entry whose test convention the probe
#   does not know is exit 2 unless `test_globs:` is declared.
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

IFS= read -r -d '' PY <<'PYEOF'
import os, re, subprocess, sys

# An EXISTING file matching one of these is a test (a NEW one is allowed). The context may add `test_globs:`.
TEST_PATTERNS = [
    r'(^|/)(tests?|__tests__|spec|testdata)/',
    r'(^|/)(tests?|__tests__|spec|testdata)/(.*/)?(fixtures?|golden)/', r'(^|/)(fixtures?|golden)/',
    r'_(test|spec)\.[A-Za-z0-9]+$', r'(^|/)test_[^/]*\.[A-Za-z0-9]+$',
    r'[_-]selftest\.', r'(^|/)[^/]*\.(test|spec)\.[A-Za-z0-9]+$', r'(^|/)[^/]*Tests?\.(java|kt|cs|swift)$',
]
# Languages whose test convention the patterns above cover. A context `languages:` entry outside this set is refused
# (exit 2) unless the context also declares `test_globs:`: guessing a convention is how a test escapes the guard.
KNOWN_LANGS = {'go', 'python', 'rust', 'javascript', 'typescript', 'java', 'kotlin', 'csharp', 'swift', 'shell',
               'bash', 'c', 'cpp', 'ruby', 'php', 'sh'}
BAD_ENTRY = re.compile(r'[\s()<>"\'`$;|&\\!{}\[\]\x00-\x1f]')

def die(msg):
    print(f"write-mask-check: {msg}", file=sys.stderr); sys.exit(2)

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
    return re.compile('^' + out + '$', re.S)

def read_block(lines, key):
    items, on, found = [], False, False
    for ln in lines:
        s = re.sub(r'(^|\s)#.*$', '', ln).rstrip()
        m = re.match(r'^\s*' + key + r':\s*(.*)$', s)
        if m:
            on, found = True, True
            items += [x for x in re.split(r'\s*,\s*', m.group(1).strip().strip('[]')) if x]
            continue
        if on:
            m = re.match(r'^\s*-\s+(.+)$', s)
            if m: items.append(m.group(1).strip())
            elif s.strip(): on = False
    return found, [i.strip('`"\' ') for i in items]

def read_context(path):
    try: lines = open(path, encoding='utf-8').read().splitlines()
    except OSError as e: die(f"cannot read context {path}: {e}")
    found, items = read_block(lines, 'do_not_touch')
    if not found: die(f"{path} has no do_not_touch: block; no mask, nothing checked")
    for i in items:
        if '<' in i or '>' in i: die(f"{path}: do_not_touch holds an unfilled slot '{i}'")
    if not items: die(f"{path}: do_not_touch is empty; an empty mask protects nothing")
    _, extra = read_block(lines, 'test_globs')
    _, langs = read_block(lines, 'languages')
    for l in langs:
        if l.lower() not in KNOWN_LANGS and not extra:
            die(f"{path}: language '{l}' has no known test convention; declare test_globs: in the context (nothing guessed)")
    return items, extra

def base_tree(ref):
    r = subprocess.run(['git', 'ls-tree', '-r', '--name-only', '-z', ref], capture_output=True)
    if r.returncode != 0: die("cannot list the base tree (git ls-tree " + ref + "): " + r.stderr.decode(errors='replace').strip())
    return [x for x in r.stdout.decode(errors='surrogateescape').split('\0') if x]

def prepare_mask(raw, tree):
    """-> [(entry, regex)]. Refuses an entry that is not path-glob shaped or matches nothing at BASE."""
    out = []
    for e in raw:
        new_ok = e.endswith('!new')
        ent = e[:-4] if new_ok else e
        if not ent or BAD_ENTRY.search(ent) or ent.startswith('/') or '..' in ent.split('/'):
            die(f"mask entry '{e}' is not a path glob (no whitespace, parentheses, quotes, '..' or leading '/'): it would protect nothing")
        res = [glob_re(ent)]
        if not re.search(r'[*?]', ent) and not ent.endswith('/'): res.append(glob_re(ent + '/**'))
        if not new_ok and not any(r.match(t) for t in tree for r in res):
            die(f"mask entry '{e}' matches no path in the base tree: a typo or prose protects nothing (append '!new' only for a path that does not exist yet)")
        out += [(ent, r) for r in res]
    return out

def parse_z(data):
    """git diff --name-status --no-renames -z -> [(status, path)]; refuses anything it cannot parse with certainty."""
    if not data: die("the diff is empty: nothing was checked, which is not a pass")
    if b'\0' not in data or not data.endswith(b'\0'):
        die("diff input is not NUL-separated (need `git diff --name-status --no-renames -z`): refused, a line-split parse can be fooled by a crafted path")
    toks = data.decode('utf-8', errors='surrogateescape').split('\0')[:-1]
    rows, i = [], 0
    while i < len(toks):
        st = toks[i]
        m = re.fullmatch(r'([ACDMRTUXB])(\d*)', st)
        if not m: die(f"unreadable status token {st!r} in the diff: refused")
        n = 2 if m.group(1) in 'RC' else 1
        paths = toks[i + 1:i + 1 + n]
        if len(paths) != n or any(not p for p in paths): die("truncated or empty path in the diff input: refused")
        if m.group(1) == 'R': rows += [('D', paths[0]), ('A', paths[1])]
        elif m.group(1) == 'C': rows.append(('A', paths[1]))
        else: rows.append((m.group(1), paths[0]))
        i += 1 + n
    return rows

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
    extra = []
    if not masks:
        if not ctx: die("no mask: pass --context FILE or --mask GLOB, or set PROD_CONTEXT_DIR")
        masks, extra = read_context(ctx)
    if stdin:
        data = sys.stdin.buffer.read()
    else:
        if not base: die("give --base REF (or --diff-stdin)")
        r = subprocess.run(['git', 'diff', '--name-status', '--no-renames', '-z', base, head], capture_output=True)
        if r.returncode != 0: die("git diff failed: " + r.stderr.decode(errors='replace').strip())
        data = r.stdout
    rows = parse_z(data)
    mre = prepare_mask(masks, base_tree(base or 'HEAD'))
    testre = [re.compile(p) for p in TEST_PATTERNS] + [glob_re(g) for g in extra]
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
            if g: used.add(g); notices.append(f"NOTICE override: {p!r} ({why}) waived by '{g}', approver {who}")
            else: rest.append((st, p, why))
        if not used: die("WRITE_MASK_OVERRIDE matches no violating path in this diff: refused (a waiver that waives nothing is a typo)")
        viol = rest
    for n in notices: print(n)
    for st, p, why in viol: print(f"VIOLATION {st} {p!r}: {why}")
    if viol:
        print(f"write-mask-check: FAIL ({len(viol)} protected path(s) changed; an implementer bails with blocked_on: tcb:<artifact> or existing-test)")
        return 1
    print(f"write-mask-check: ok ({len(rows)} changed path(s), none protected" + (f", {len(notices)} overridden" if notices else "") + ")")
    return 0

sys.exit(main(sys.argv[1:]))
PYEOF
command -v python3 >/dev/null 2>&1 || { echo "write-mask-check: python3 not found; nothing checked" >&2; exit 2; }
exec python3 -I -c "$PY" "$@"
