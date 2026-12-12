#!/usr/bin/env bash
: "${here?}" "${tmp?}" "${GUARD?}" "${skills?}" "${total?}"  # the contract: shared variables the entry (selftest.sh) assigns before sourcing this part
# selftest.d/kp-helpers.sh -- the keepcell property/mutation helpers (kpdirect kprun kpnames kpmut kpprop kppmut kpempty, $tmp/kpprop.py) moved out of 01-03 VERBATIM, plus slice_mine.
# Sourced by ../selftest.sh in EVERY part (never inside `if owned g1`): the kp cases are sliced across the kp parts (SLICES below).
# SLICES: the kp mutation/property units (kp-units.sh) are the slow bulk of the old core part. Each unit is guarded by `slice_mine <unit id>`; the
# unit at position i (call order, 0-based) belongs to group gkp$((i % KP_N)), owned by part kp$((i % KP_N)). Every part consults every guard (so its
# accounting sees the same unit list); only the owning part runs the body. Case 17q (selftest.sh) proves the ids are unique, the count is the pinned
# one (a unit cannot be dropped silently), every unit this part owns ran a case, and this part ran exactly its positions mod KP_N.
KP_N=4; KP_UNITS=""; KP_MINE=""; KP_OPEN=""; KP_T0=0; KP_EMPTY=""
kp_close() { if [[ -n "$KP_OPEN" ]] && (( total <= KP_T0 )); then KP_EMPTY="$KP_EMPTY $KP_OPEN"; fi; KP_OPEN=""; }
slice_mine() { # <unit id> -> 0 iff this part owns the unit at this position
  kp_close
  local pos; pos=$(printf '%s\n' $KP_UNITS | grep -c . || true)
  KP_UNITS="$KP_UNITS $1"
  if [[ " $PART_GROUPS " == *" gkp$((pos % KP_N)) "* ]]; then KP_MINE="$KP_MINE $1"; KP_OPEN="$1"; KP_T0=$total; return 0; fi
  return 1
}
# 7al-7ay: what the kept answer must NOT damage (a file path, a benign env value, a cell name, an earlier cell, a missing answer). Fake tokens are
# built from pieces here, like the ones above.
KP_PATH="internal/business/positions/infrastructure/persistence/sqlcgen/queries2.sql.go"; KP_HEX="0123456789abcdef""0123456789abcdef""01234567"
KP_B64="AbCd1234""AbCd1234""AbCd1234""AbCd1234""AbCd1234"; KP_AK="ak-""Zy81Qw4Lm9Xp2Rt7"; KP_FARM="zeb""ra-q"   # 7 chars: under a substring-only name (MONKEY_FARM) a value needs 8+
kpdirect() { # kpdirect <lib dir> <workroot> -> failing ids (path, hex, b64, env-name, env-value, env-key, overwrite, noanswer)
  local w="$2" bad="" f="$2/o/a.txt" rc
  rm -rf "$w"; mkdir -p "$w"; printf 'p %s h %s b %s mode true farm %s key %s short abc12 END' "$KP_PATH" "$KP_HEX" "$KP_B64" "$KP_FARM" "$KP_AK" >"$w/ans.txt"
  env -i PATH="$PATH" MONKEY_MODE=true MONKEY_FARM="$KP_FARM" API_KEY="$KP_AK" SHORT_TOKEN=abc12 "$GUARD" python3 -I -B "$1/keepcell.py" "$w/ans.txt" "$f" 65536
  grep -qF -- "$KP_PATH" "$f" || bad="$bad path"
  grep -qF -- "$KP_HEX" "$f" && bad="$bad hex"
  grep -qF -- "$KP_B64" "$f" && bad="$bad b64"
  grep -qF -- "farm $KP_FARM" "$f" || bad="$bad env-name"
  grep -qF -- "mode true" "$f" && grep -qF -- "short abc12" "$f" || bad="$bad env-value"
  grep -qF -- "$KP_AK" "$f" && bad="$bad env-key"
  printf 'other' >"$w/ans2.txt"; "$GUARD" python3 -I -B "$1/keepcell.py" "$w/ans2.txt" "$f" 65536 2>/dev/null; rc=$?
  { [[ $rc -eq 3 ]] && grep -q '^p internal' "$f"; } || bad="$bad overwrite"
  : >"$w/empty.txt"; KEEPCELL_REASON="timeout" "$GUARD" python3 -I -B "$1/keepcell.py" "$w/empty.txt" "$w/o/b.txt" 65536
  [[ "$(head -n1 "$w/o/b.txt")" == "# no answer: timeout" ]] || bad="$bad noanswer"
  # 5 MB inputs that made a pattern superlinear: one long run, "a." x N (URL scheme restart), a JWT prefix, "eyJ" x N (a start at every offset), "a@" + "a." x N
  local n=0 gen
  for gen in '"a"*5500000' '"a."*2750000' '"eyJ"+"a"*5500000' '"eyJ"*1800000' '"a@"+"a."*2750000' '"a.b.c."*900000' '"password=abcdefghij "*275000'; do
    n=$((n+1)); python3 -I -B -c "import sys; sys.stdout.write($gen)" >"$w/big$n.txt"
    # the verdict is 12 CPU seconds (ulimit -t, SIGXCPU), not 12 wall seconds: wall time grows with host load (a loaded host reported "bad: slow" on a linear
    # pattern), CPU time does not; the 120 s wall limit is only the hang guard. A superlinear pattern burns minutes of CPU, so it still trips.
    ( ulimit -t 12; exec python3 -I -B "$1/limited.py" 120 -- "$GUARD" python3 -I -B "$1/keepcell.py" "$w/big$n.txt" "$w/o/big$n.out" 65536 ) >/dev/null 2>&1 || { bad="$bad slow"; : >"$tmp/timedout"; break; }   # the CPU-limit KILL (rc 137) is this check's verdict ("slow"), not a hang: GUARD's marker would turn the case into a second, wrong FAIL ("timed out"), and the mutants that must be RED on 'slow' could never be
  done
  echo "${bad# }"
}
kprun() { # kprun <ed> <w> <task dir> <out> [ENV=..]...
  local ed="$1" t="$3" o="$4"; shift 4; inroot
  env "$@" EVAL_SKILLS_ROOT="$skills" "$GUARD" bash "$ed/run.sh" --task "$t" --arm skill --host stub --rep 1 --out "$o" >/dev/null 2>&1
}
kpnames() { # kpnames <ed> <w> -> failing ids (collide, refuse, outtxt, timeout)
  local ed="$1" w="$2" bad="" r="$2/r.jsonl" secs=$((4000 + RANDOM % 900)) c row
  rm -rf "$w"; mkdir -p "$w"; c="$w/c"
  REF_OUT="ANS-ONE" mktask "$c" prod-review "t-a b" heldout jsonobj >/dev/null; REF_OUT="ANS-TWO" mktask "$c" prod-review "t-a_b" heldout jsonobj >/dev/null
  for t in "t-a b" "t-a_b"; do printf '#!/usr/bin/env bash\nexit 0\n' >"$c/prod-review/$t/grade.sh"; done
  kprun "$ed" "$w" "$c/prod-review/t-a b" "$r" STUB_MODE=solve STUB_SOLVE_CMD="$c/prod-review/t-a b/reference/solve.sh"
  kprun "$ed" "$w" "$c/prod-review/t-a_b" "$r" STUB_MODE=solve STUB_SOLVE_CMD="$c/prod-review/t-a_b/reference/solve.sh"
  [[ "$(ls "$w/r/cells" 2>/dev/null | wc -l | tr -d " ")" == 2 ]] || bad="$bad collide"
  kprun "$ed" "$w" "$c/prod-review/t-a b" "$r" STUB_MODE=solve STUB_SOLVE_CMD="$c/prod-review/t-a b/reference/solve.sh"
  row="$(tail -n1 "$r")"
  python3 -I -B -c 'import json,sys; sys.exit(0 if json.loads(sys.stdin.read()).get("cell_kept") is False else 1)' <<<"$row" 2>/dev/null || bad="$bad refuse"
  kprun "$ed" "$w" "$c/prod-review/t-a b" "$w/res.txt" STUB_MODE=solve STUB_SOLVE_CMD="$c/prod-review/t-a b/reference/solve.sh"
  { [[ -f "$w/res.txt" && -n "$(ls "$w/res.txt.run/cells" 2>/dev/null)" ]]; } || bad="$bad outtxt"
  REF_OUT="x" TASK_TIMEOUT=2 mktask "$c" prod-review t-slow dev good >/dev/null
  kprun "$ed" "$w" "$c/prod-review/t-slow" "$w/slow.jsonl" STUB_MODE=timeout STUB_CHILD_SECS="$secs"
  [[ "$(head -n1 "$w/slow/cells/t-slow__skill__1.txt" 2>/dev/null)" == "# no answer: timeout"* ]] || bad="$bad timeout"
  echo "${bad# }"
}
kpmut() { # kpmut <id> <file> <sed> <want id> <fn>: mutate a copy, the case fn must name <want id>
  local m="$tmp/kp-mut-$1" out
  rm -rf "$m"; mkdir -p "$m/ed"; cp -R "$here/run.sh" "$here/lib" "$here/hosts" "$m/ed/"
  sed -i.bak "$3" "$m/ed/$2"; rm -f "$m/ed/$2.bak"
  if cmp -s "$here/$2" "$m/ed/$2"; then note "7$1 mutation applied" 1 "sed changed nothing in $2"; return; fi
  if [[ "$5" == kpdirect ]]; then out="$(kpdirect "$m/ed/lib" "$m/w" 2>&1)"; else out="$(kpnames "$m/ed" "$m/w" 2>&1)"; fi
  if [[ "$out" == *"$4"* ]]; then r=0; else r=1; fi; note "7$1 mutant RED on '$4'" "$r" "got: $out"
}
# 7ay-7bd: PROPERTY cases, generated at run time from a fixed seed (no secret-shaped literal here): N=200 tokens per shape embedded in a
# sentence must be redacted at >= 99 % (>= 198/200; measured 198-200), every env-name form too, and the counter-set (200 nested file paths with
# digits, 50 snake/camel/kebab identifiers, common literals under MONKEY_MODE-like names) must SURVIVE at 100 %. The measured rates go to $tmp/kpprop.rates.
cat >"$tmp/kpprop.py" <<'KPPROP'
import os, random, re, string, sys
sys.path.insert(0, sys.argv[1])
import keepcell as k
rates = open(sys.argv[2], "a")
r = random.Random(20261207)
N = int(sys.argv[5]) if len(sys.argv) > 5 and sys.argv[5] else 200   # samples per shape / list cell (argv[5]: a mutant that moves a rate by ~1 point needs more)
bad = []
# CELL FILTER (mutant runs): argv[3] = comma list of cell labels (a label matches by PREFIX), argv[4] = samples for the 2000-sample cells (floors scale with it).
# Unfiltered (the real run) every cell runs once at 2000. A filtered run that executed none of its cells reports NO-CELL-RAN: a mutant must never "pass" by running nothing.
ONLY = ([x for x in sys.argv[3].split(",") if x] if len(sys.argv) > 3 else None) or None   # an EMPTY filter is no filter (it once ran zero cells and passed)
NS = int(sys.argv[4]) if len(sys.argv) > 4 and sys.argv[4] else 2000
ran = []
FLOOR = float(sys.argv[6]) if len(sys.argv) > 6 and sys.argv[6] else 0.99
def on(label):
    if ONLY is None or any(label.startswith(x) for x in ONLY):
        ran.append(label); return True
    return False
# PINNED cell table: the label of EVERY cell this runner defines, kept static and compared as a MULTISET with what the real run executed: every pinned
# label executed exactly once (an early return inside on() shrinks `ran`; this list cannot shrink with it). Adding or removing a cell without editing this
# list is red (CELLS-EXECUTED), and so is a cell that on() silently skips or that runs twice (DUPLICATE).
PINNED = [
    'HEX-40', 'a1b2-x12', 'aws-key-id', 'b32-32', 'b64-40', 'b64-44=', 'bcrypt-shape', 'bearer', 'chunk1-b32', 'chunk1-lc36-dig2', 'chunk2-b32-dig1',
    'chunk2-b64url', 'chunk3-b32', 'chunk3-b64url-dig2', 'chunk3-lc36', 'chunk3-ragged-b32', 'chunk3-ragged-lc36', 'chunk3x8-b32-dig1',
    'chunk3x8-lc36-dig2', 'chunk3x9-b32', 'cmdsub-14)', 'cmdsub-15', 'cmdsub-echo-20', 'dates-survive', 'dates-then-b32x3', 'dates-then-hex2',
    'dates-then-secret32', 'dollar-15', 'dot-3part', 'dot-cookie', 'dot-json', 'dot-next', 'dot-preceded', 'dot-provider', 'env-APIKEY',
    'env-API_KEY-7', 'env-DB_PASSWD-12lc', 'env-DB_PASSWD-12mix', 'env-DB_PASSWORD-6', 'env-PASSWD', 'env-PGPASSWORD-12lc', 'env-PGPASSWORD-12mix',
    'env-SESSIONID', 'github-tok', 'hex-40', 'hex40-2piece', 'hex40-3piece', 'hex64-2piece', 'hex64-3piece', 'known-cost-numpath56', 'lb32-4piece',
    'lb32-5piece', 'lc36-40', 'letter2digit-x12', 'numpath-.J7q9', 'pem', 'pg-url-pw', 'slack-tok', 'slash64-json', 'slash88-json', 'survive-dated',
    'survive-ident', 'survive-literals', 'survive-numpath-ext', 'survive-path', 'survive-realistic', 'survive-short-dirs', 'survive-single-letter',
    'text-rule', 'url64-40', 'uuid',
]
A = string.ascii_letters + string.digits
B64 = A + "+/"
U64 = A + "-_"
for var in ("USER", "LOGNAME", "HOME"):
    os.environ.pop(var, None)
def g(al, n):
    return "".join(r.choice(al) for _ in range(n))
def one(f):  # a token that is its own secret
    return lambda: (lambda t: (t, [t]))(f())
HEXL = "0123456789abcdef"
def chunkcase(al, cs, ins=0, lo=32, hi=64):  # a secret of lo-hi chars cut into cs-char `/` segments (+ ins digit-only segments inserted): "short" segments only
    def f():
        t = g(al, r.randint(lo, hi)); segs = [t[i:i + cs] for i in range(0, len(t), cs)]
        for _ in range(ins):
            segs.insert(r.randrange(len(segs) + 1), g(string.digits, r.randint(1, 3)))
        c = "/".join(segs); return (c + ".json", [c])
    return f
# (base64url ragged measured 197/200: a 27-char secret with no digit by chance is not _looks_random, 1 %; not asserted)
def raggedcase(al):  # width 3 x 8, then ONE segment of 2 and ONE of 1 (a ragged tail): the cut is still one width for 8 of 10 segments
    def f():
        t = g(al, 27); c = "/".join([t[i:i + 3] for i in range(0, 24, 3)] + [t[24:26], t[26:]]); return (c + ".json", [c])
    return f
B32 = string.ascii_uppercase + "234567"; LC36 = string.ascii_lowercase + string.digits
def slashed(n):  # random base64 of n chars FILTERED to those with 4+ slashes (the slash count must never spare a run)
    while True:
        t = g(B64, n)
        if t.count("/") >= 4:
            return t
SH = {
    "b64-40": one(lambda: g(B64, 40)), "b64-44=": one(lambda: g(B64, 43) + "="), "url64-40": one(lambda: g(U64, 40)),
    "hex-40": one(lambda: g(HEXL, 40)), "HEX-40": one(lambda: g(HEXL.upper(), 40)),
    "lc36-40": one(lambda: g(string.ascii_lowercase + string.digits, 40)), "b32-32": one(lambda: g(string.ascii_uppercase + "234567", 32)),
    "uuid": one(lambda: "-".join(g(HEXL, n) for n in (8, 4, 4, 4, 12))),
    "aws-key-id": one(lambda: "AK" + "IA" + g(string.ascii_uppercase + string.digits, 16)),
    "github-tok": one(lambda: "gh" + "p_" + g(A, 36)),
    "slack-tok": one(lambda: "xo" + "xb-" + g(string.digits, 12) + "-" + g(string.digits, 12) + "-" + g(A, 24)),
    "pem": lambda: (lambda b: ("-----BEGIN " + "RSA PRIVATE KEY----- " + b + " -----END " + "RSA PRIVATE KEY-----", [b]))(g(B64, 60)),
    "bearer": lambda: (lambda b: ("Authorization: Bear" + "er " + b, [b]))(g(U64, 40)),
    "pg-url-pw": lambda: (lambda b: ("postgres://app:" + b + "@db.internal:5432/x", [b]))(g(A, 16)),
    "dot-provider": lambda: (lambda b: ("ya29." + b, [b]))(g(U64, 60)),
    "dot-cookie": lambda: (lambda a, b: (a + "." + b, [a, b]))(g(A, 32), g(U64, 43)),
    "dot-3part": lambda: (lambda a, b, c: (a + "." + b + "." + c, [a, b, c]))(g(U64, 22), g(U64, 40), g(U64, 43)),
    "dot-json": lambda: (lambda b: (b + ".json", [b]))(g(B64, 40)),
    "dot-preceded": lambda: (lambda b: ("." + b, [b]))(g(B64, 40)),
    "dot-next": lambda: (lambda b: (b + ".next", [b]))(g(U64, 40)),
    "slash64-json": lambda: (lambda b: (b + ".json", [b]))(slashed(64)),
    "slash88-json": lambda: (lambda b: (b + ".json", [b]))(slashed(88)),
    "chunk3-b32": chunkcase(B32, 3), "chunk3-lc36": chunkcase(LC36, 3), "chunk2-b64url": chunkcase(U64, 2), "chunk1-b32": chunkcase(B32, 1),
    "chunk1-lc36-dig2": chunkcase(LC36, 1, 2), "chunk2-b32-dig1": chunkcase(B32, 2, 1), "chunk3-b64url-dig2": chunkcase(U64, 3, 2),
    "chunk3x8-b32-dig1": chunkcase(B32, 3, 1, 24, 24), "chunk3x8-lc36-dig2": chunkcase(LC36, 3, 2, 24, 24), "chunk3x9-b32": chunkcase(B32, 3, 0, 27, 27),
    "chunk3-ragged-b32": raggedcase(B32), "chunk3-ragged-lc36": raggedcase(LC36),
    "cmdsub-echo-20": lambda: (lambda b: ("password=$(echo " + b + ")", [b]))(g(A, 20)),
    "cmdsub-15": lambda: (lambda b: ("password=$(" + b, [b]))(g(A, 15)), "cmdsub-14)": lambda: (lambda b: ("password=$(" + b + ")", [b]))(g(A, 14)),
    "dollar-15": lambda: (lambda b: ("password=$" + b, [b]))(g(A, 15)),
    "bcrypt-shape": lambda: (lambda b: ("password=$2b$12$" + b, [b]))(g(A + "./", 53)),
    "numpath-.J7q9": lambda: (lambda b: (b + ".J7q9x", [b]))(shortpath()),
}
def shortpath():  # a path of 16 short segments: 8 of 1-3 alphanumerics and 8 of 1-4 digits (<= 8 chunks, so a lowercase extension spares it; mutant bi
    L = [g(A, r.randint(1, 3)) for _ in range(8)] + [g(string.digits, r.randint(1, 4)) for _ in range(8)]   # spares it with ANY extension).
    r.shuffle(L); return "/".join(L)   # 9+ letter-bearing short segments and no word-like one is a chunked secret instead (chunk3-*)
# lowercase base32 of 32 chars cut by "/" into 4- and 5-char pieces + .json: the `[a-z]{4,}` word rule spared ~1.1 % of these (a piece has no digit 44 % of the
# time, so some secrets are ALL "words"); the word LIST does not (measured 0.2 % kept = master's rate). 2000 per width, floor 99.5 %.
def lb32cut(w):
    t = g(string.ascii_lowercase + "234567", 32); return "/".join(t[i:i + w] for i in range(0, 32, w)) + ".json"
def gone(sec, out):
    return all(x[:16] not in out and x[-16:] not in out for x in sec)
def tally(label, hit, n=N):
    rates.write("%s redacted %d/%d\n" % (label, hit, n))
    if hit < FLOOR * n:   # the floor: >= 99 % (198 of 200)
        bad.append(label)
for name, f in SH.items():
    if not on(name):
        continue
    hit = 0
    for _ in range(N):
        frag, sec = f(); hit += gone(sec, k.scrub("the value %s was seen here" % frag))
    tally(name, hit)
def envcase(label, name, mk):
    if not on("env-" + label):
        return
    hit = 0
    for _ in range(N):
        v = mk(); os.environ[name] = v; out = k.scrub("x %s y" % v); del os.environ[name]; hit += (v not in out)
    tally("env-" + label, hit)
for nm in ("APIKEY", "PASSWD", "SESSIONID"):
    envcase(nm, nm, lambda: g(A, 31))   # 31, not 32+: a longer value is taken by the LONG rule and would not test the env rule
envcase("API_KEY-7", "API_KEY", lambda: g(A, 7)); envcase("DB_PASSWORD-6", "DB_PASSWORD", lambda: g(A, 6))
LC = string.ascii_lowercase
for nm in ("PGPASSWORD", "DB_PASSWD"):
    envcase(nm + "-12lc", nm, lambda: g(LC, 12)); envcase(nm + "-12mix", nm, lambda: g(A, 12))
# the same names written in the TEXT, no variable set
hit = 0
run_text_rule = on("text-rule")   # ONCE: the cell table is a multiset, a second on() of the same label is a second execution
for _ in range(N if run_text_rule else 0):
    nm = r.choice(["PASSWORD", "PGPASSWORD", "passwd", "DB_PASSWD", "api_token", "client_secret"]); v = g(r.choice([LC, A]), r.randint(8, 14))
    hit += (v not in k.scrub("%s%s%s" % (nm, r.choice(["=", ": ", " = "]), v)))
if run_text_rule:
    tally("text-rule", hit)
W = "internal business positions infrastructure persistence validation report final review order trade account margin liquidation funding venue market handler service repository adapter command query domain gateway signer snapshot replay outbox ledger settlement reconcile exposure instrument leverage collateral".split()
def words(n):
    ws = [r.choice(W) for _ in range(n)]
    if r.random() < 0.5:
        i = r.randrange(n); ws[i] += r.choice(["2", "v2", "64"])
    return ws
def mkpath():
    while True:
        p = "/".join(words(r.randint(3, 9))) + (r.choice([".go", ".sql.go", ".py", ".md", ".yaml"]) if r.random() < 0.5 else "")
        if 32 <= len(p) <= 120:
            return p
def mknumpath():
    return "/".join(g(string.digits, r.randint(1, 4)) for _ in range(16)) + r.choice([".go", ".py", ".md", ".json"])
def mkid():
    while True:
        ws = words(r.randint(4, 8)); kind = r.choice("skc")
        x = {"s": "_".join(ws), "k": "-".join(ws), "c": ws[0] + "".join(w.title() for w in ws[1:])}[kind]
        if 32 <= len(x) <= 80:
            return x
def survive(label, items, fmt):
    if not on("survive-" + label):
        return
    hit = 0
    for t in items:
        s = fmt % t; hit += (k.scrub(s) == s)
    rates.write("survive %s %d/%d\n" % (label, hit, len(items)))
    if hit != len(items):
        bad.append("survive-" + label)
survive("path", [mkpath() for _ in range(N)], "see %s for the finding")
# KNOWN COST (keepcell docstring, RESIDUAL GAPS): a deep path of 5-6 DIGIT segments followed by an extension is REDACTED, not spared (a digit run of
# that length looks like a token). survive("numpath-ext") above only generates 1-4 digit segments, so this pins the other side: 200 generated paths
# of 6-9 segments of 5-6 digits + .json must be redacted. Measured 199-200 of 200; the floor is 190.
hit = 0
run_kc56 = on("known-cost-numpath56")   # ONCE: the cell table is a multiset, a second on() of the same label is a second execution
for _ in range(N if run_kc56 else 0):
    s = "see %s for the finding" % ("/".join(g(string.digits, r.randint(5, 6)) for _ in range(r.randint(6, 9))) + ".json"); hit += (k.scrub(s) != s)
if run_kc56:
    rates.write("known-cost numpath-5-6-ext redacted %d/%d\n" % (hit, N))
    if hit < 190:
        bad.append("known-cost-numpath56")
survive("single-letter", ["/".join(g(string.ascii_lowercase, 1) for _ in range(r.randint(9, 40))) + ".go" for _ in range(N)], "see %s for the finding")
survive("short-dirs", ["/".join([r.choice(["v2", "x86", "api", "v1", "db", "sql", "tx", "io", "src", "pkg"]) for _ in range(r.randint(3, 6))] + [r.choice(["handlers", "internal", "service"]) for _ in range(2)] + ["tx.go"]) for _ in range(N)], "see %s for the finding")
survive("dated", ["/".join([str(r.randint(2020, 2026)), "%02d" % r.randint(1, 12), "%02d" % r.randint(1, 28), "%04d" % r.randint(0, 9999)] + [r.choice(["a", "b", "v2", "db", "x86", "api"]) for _ in range(r.randint(1, 6))] + ["report"]) + ".json" for _ in range(N)], "see %s for the finding")
# realistic deep paths from common SHORT dir names (a few NOT in keepcell's SHORTDIRS), depth 6-14, with and without one 4+-letter word dir:
# measured 810/810; floor 98 %. Without it a uniform-width dictionary of dir names would read as a chunked secret.
RN = "usr lib lib64 bin etc var opt src pkg cmd api v1 v2 v1beta1 v2alpha1 db sql tx io fs net os ui js css img doc app x86 arm amd64 go rs py rb foo bar baz qa ml".split()
real = []
for word in (0, 1):
    for d in range(6, 15):
        for _ in range(45):
            sg = [r.choice(RN) for _ in range(d)]
            if word:
                sg[r.randrange(d)] = r.choice("internal handlers service positions config models vendor scripts public static assets tests docs build dist target migrations templates utils common".split())
            real.append("/".join(sg) + "/" + r.choice(["main.go", "tx.go", "report.json", "index.js", "schema.sql", "lib.rs"]))
# word dirs NOT in keepcell's DIRWORDS (they go through the bigram test, as on master): measured 0/18000 redacted at depth 6-14 (master 23 %, old head 72 %)
for _ in range(300):
    sg = [r.choice(RN) for _ in range(r.randint(6, 14))]; sg[r.randrange(len(sg))] = r.choice("billing invoices reconciler ledger onboarding checkout scheduler notifier".split())
    real.append("/".join(sg) + "/main.go")
# UNIFORM-width real paths: every dir 3 chars, all common names (usr/lib/bin/etc/var/opt/src/pkg/cmd/app/x.go): a uniform cut of real names must survive;
# this is what the dir-name share is for (mutant br)
for _ in range(200):
    real.append("/".join(r.choice("usr lib bin etc var opt src pkg cmd app api sql x86 x64 k8s v10 v11 v12".split()) for _ in range(r.randint(9, 14))) + "/x.go")
# project-specific short dir names (NOT in the dictionary), widths 1-3 mixed: only the uniform-width test spares them (mutant bq)
for _ in range(200):
    real.append("/".join(r.choice("foo bar baz qa ml ab k8 z9 pq rs1 x ty zed mq".split()) for _ in range(r.randint(9, 14))) + "/x.go")
if on("survive-realistic"):
    hit = sum(1 for p in real if k.scrub("see %s for the finding" % p) == "see %s for the finding" % p)
    rates.write("survive realistic %d/%d\n" % (hit, len(real)))
    if hit < 0.98 * len(real):
        bad.append("survive-realistic")
# DATES: a literal in-range y<2 digits>/m01-12/d01-31 triple is ignored by keepcell's chunk test; nothing looser (a `[a-z][0-9]{1,2}` clause spared hex).
# date paths (2-4 triples among dictionary dirs, 2000) must survive (floor 98 %; the old head redacted ~80 %); a triple followed by a secret does not
# license it (32-char secret, chunked hex 2-char, chunked b32 3-char: floor 99 %); 12 random letter+2-digit pieces are NOT dates (floor 99 %).
def dpiece(): return "y%02d/m%02d/d%02d" % (r.randint(0, 30), r.randint(1, 12), r.randint(1, 28))
def pcs(t, w): return "/".join(t[i:i + w] for i in range(0, len(t), w))
def dcell(label, mk, want_redacted, floor):
    if not on(label):
        return
    floor = floor * NS // 2000; hit = 0
    for _ in range(NS):
        c = mk(); out = k.scrub("the value %s was seen" % c); hit += (c not in out) if want_redacted else (c in out)
    rates.write("%s %s %d/%d\n" % (label, "redacted" if want_redacted else "survive", hit, NS))
    if hit < floor:
        bad.append(label)
dcell("dates-survive", lambda: "/".join([r.choice(RN) for _ in range(r.randint(1, 6))] + ["logs"] + [dpiece() for _ in range(r.randint(2, 4))] + ["app.log"]), False, 1960)
dcell("dates-then-secret32", lambda: dpiece() + "/" + g(A, 32) + ".json", True, 1980)
dcell("dates-then-hex2", lambda: dpiece() + "/" + pcs(g(HEXL, 40), 2) + ".json", True, 1980)
dcell("dates-then-b32x3", lambda: dpiece() + "/" + pcs(g(B32, 40), 3) + ".json", True, 1980)
dcell("letter2digit-x12", lambda: "/".join(g(string.ascii_lowercase, 1) + g(string.digits, 2) for _ in range(12)) + ".json", True, 1980)
# hex secrets cut by "/" into 2- and 3-char pieces (a `[a-z][0-9]{1,2}` "date piece" clause matched ~23 % of 2-char hex pieces and spared them): 2000 each, floor 99 %
for hn in (40, 64):
    for hw in (2, 3):
        if not on("hex%d-%dpiece" % (hn, hw)):
            continue
        hit = 0
        for _ in range(NS):
            t = g(HEXL, hn); c = "/".join(t[i:i + hw] for i in range(0, hn, hw)) + ".json"; hit += (c not in k.scrub("the value %s was seen" % c))
        rates.write("hex%d-%dpiece redacted %d/%d\n" % (hn, hw, hit, NS))
        if hit < 0.99 * NS:
            bad.append("hex%d-%dpiece" % (hn, hw))
c = "/".join("%s%d" % (ch, i % 9 + 1) for i, ch in enumerate("abcdefghijkl")) + ".json"
if on("a1b2-x12"):
    rates.write("a1/b2 x12 redacted %d/1\n" % (c not in k.scrub("the value %s was seen" % c)))
    if c in k.scrub("the value %s was seen" % c):
        bad.append("a1b2-x12")
for w in (4, 5):
    if not on("lb32-%dpiece" % w):
        continue
    hit = 0
    for _ in range(NS):
        c = lb32cut(w); hit += (c not in k.scrub("the value %s was seen" % c))
    rates.write("lb32-%dpiece redacted %d/%d\n" % (w, hit, NS))
    if hit < 0.995 * NS:
        bad.append("lb32-%dpiece" % w)
survive("numpath-ext", [mknumpath() for _ in range(N)], "see %s for the finding")
survive("ident", [mkid() for _ in range(50)], "the symbol %s is unused")
lit = []
for nm in ("MONKEY_MODE", "TURKEY_ENABLED", "PASSIVE_FLAG", "AUTHOR_NAME", "TOKENIZER_MODE", "SESSIONS_ENABLED"):
    for v in ("true", "false", "yes", "no", "on", "off", "none", "null", "1", "42", "3.14", "0", "8080"):
        os.environ[nm] = v; s = "flag %s end" % v; lit.append(k.scrub(s) == s); del os.environ[nm]
for s in ("password: true", "token: null", 'secret_key = os.environ["X"]', "password=${DB_PASSWORD}", "token: <your-token>", "password: ********",
          "PGPASSWORD=$PGPW", "passwd: xxxxxxxx", "password: 12345678", "PASSWORD=" + "None", "password=$DB_PASS", "password=${DB_PASS}", "password=$(cat f)", "password=$(whoami)", "password=$(/usr/bin/cat /run/secrets/db)", "password=$(cat /run/secrets/db)", "password=$(vault kv get -field=password secret/app/db)", "password=$(aws ssm get-parameter --name /app/db/password --with-decryption)", "password=$db_pass_file",
          "see 2026/12/07/0042/report.json ok", "see src/v2/x86/internal/handlers/user_service.go ok"):
    lit.append(k.scrub(s) == s)
if on("survive-literals"):
    rates.write("survive literals %d/%d\n" % (sum(lit), len(lit)))
    if not all(lit):
        bad.append("survive-literals")
if not ONLY:   # the REAL run: every cell defined must have executed (a filter that leaked in, or a cell skipped any other way, is red)
    once = sum(1 for x in set(PINNED) if ran.count(x) == 1)   # pinned cells executed EXACTLY once: a rename or a double run does not count as "N of N"
    rates.write("cells executed %d of %d pinned\n" % (once, len(PINNED)))
    if not PINNED or sorted(ran) != sorted(PINNED) or len(set(PINNED)) != len(PINNED):
        bad.append("CELLS-EXECUTED-%d-OF-%d" % (once, len(PINNED)))
        bad += ["UNEXECUTED:" + x for x in sorted(set(PINNED) - set(ran))] + ["UNPINNED:" + x for x in sorted(set(ran) - set(PINNED))]
        bad += ["DUPLICATE:" + x for x in sorted(set(ran)) if ran.count(x) > 1] + ["PINNED-TWICE:" + x for x in sorted(set(PINNED)) if PINNED.count(x) > 1]
if ONLY:   # a filtered (mutant) run must have run EVERY cell it asked for, else it proves nothing
    bad += ["NO-CELL-RAN:" + x for x in ONLY if not any(l.startswith(x) for l in ran)]
print(" ".join(bad))
KPPROP
kpprop() { # kpprop <lib dir> [cells] [samples] [n] [floor] -> failing ids (cells: comma list, prefix-matched; the real run passes none and runs every cell at 2000)
  local a=(); [[ -n "${2:-}" ]] && a=("$2" "${3:-200}" "${4:-200}" "${5:-0.99}")   # NO empty argument is ever passed: no filter = no extra arguments at all
  "$GUARD" python3 -I -B "${KPPY:-$tmp/kpprop.py}" "$1" "$tmp/kpprop.rates" ${a[@]+"${a[@]}"} 2>&1
}
: >"$tmp/kpprop.rates"
cellsall() { awk '/^cells executed/ { ok = ($3 == $5 && $3 > 0) } END { exit !ok }' "$1"; }   # the real run wrote "cells executed N of N pinned", N > 0
# Each mutant runs ONLY the cell(s) it is expected to turn red (<want>, prefix-matched) plus the control cell survive-ident, at 200 samples (<ns> overrides: bv
# needs 2000 to tell 0.2 % from 1.1 %): the floors scale with the samples. A run that executed none of its cells reports NO-CELL-RAN and the mutant FAILS.
kppmut() { # kppmut <id> <sed> <want id> [ns] [n] [floor]
  local m="$tmp/kp-mut-$1" out
  rm -rf "$m"; mkdir -p "$m/lib"; cp "$here/lib/keepcell.py" "$m/lib/"
  sed -i.bak "$2" "$m/lib/keepcell.py"; rm -f "$m/lib/keepcell.py.bak"
  if cmp -s "$here/lib/keepcell.py" "$m/lib/keepcell.py"; then note "7$1 mutation applied" 1 "sed changed nothing"; return; fi
  out="$(kpprop "$m/lib" "$3,survive-ident" "${4:-200}" "${5:-200}" "${6:-0.99}")"; if [[ "$out" != *NO-CELL-RAN* && "$out" == *"$3"* ]]; then r=0; else r=1; fi; note "7$1 mutant RED on '$3'" "$r" "got: $out"
}
# 7ca-7cc: the unmutated run must execute EVERY cell it defines. A filter of "" once leaked in as an empty list, ran ZERO cells and left 7ay green.
kpempty() { # kpempty <script> -> failing ids: the script called with EMPTY filter/sample arguments (as the defect passed them) must run every cell
  : >"$tmp/kpe.rates"; local o; o="$("$GUARD" python3 -I -B "$1" "$here/lib" "$tmp/kpe.rates" "" "" "" 2>&1)"
  { [[ -z "$o" ]] && cellsall "$tmp/kpe.rates"; } && echo "" || echo "bad: [$o] $(grep -c . "$tmp/kpe.rates") rate lines"
}
