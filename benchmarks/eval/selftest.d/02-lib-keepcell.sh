#!/usr/bin/env bash
: "${tmp?}"  # the contract: shared variables the entry (selftest.sh) or an earlier part assigns; a typo or a lost part fails here, and the linter sees them as assigned
: "${here?}"  # the eval dir (selftest.sh) -- the 7kc cases below read $here/lib
# selftest.d/02-lib-keepcell.sh -- helpers and cases of section 7 (keepcell mutations, property checks); inside `if owned g1` of ../selftest.sh, moved out VERBATIM and sourced by it in file order (never run alone).
# Why a file of its own: one 3.5k-line selftest.sh cost shellcheck ~5 GB and ~12 s; small files stay small.
kpmut ap lib/keepcell.py 's|^SECRET_NAME = .*|SECRET_NAME = re.compile(r"(?i)KEY\|TOKEN")|' env-name kpdirect
kpmut aq lib/keepcell.py 's| and _env_secret(v)}| and len(v) >= 4}|' env-value kpdirect
kpmut ar lib/keepcell.py 's|os.O_EXCL|os.O_TRUNC|' overwrite kpdirect
kpmut as lib/keepcell.py 's|    if not text.strip():|    if False:|' noanswer kpdirect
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
# 7kc-7kf: kept evidence is complete (a 200 KB answer and a stream with a middle section are stored whole in <dest>.gz, a hit of the hard cap is
# written down) and a shell/compose interpolation is never mistaken for a secret. Secret-shaped inputs are built at run time from pieces.
kpev() { # kpev <lib dir> <work dir> -> failing ids (whole, stream, cap, interp, literal, newline)
  local w="$2" bad="" lib="$1" pw
  rm -rf "$w"; mkdir -p "$w"; pw="Hunt""er2xyzQ"
  python3 -I -B -c 'import sys
sys.stdout.write("".join("line %05d keep this ordinary text\n" % i for i in range(6000)))' >"$w/big.txt"   # ~200 KB, nothing secret-shaped
  python3 -I -B "$lib/keepcell.py" "$w/big.txt" "$w/o/big.txt" 65536 2>/dev/null
  { [[ "$(wc -c <"$w/o/big.txt")" -le 65536 ]] && python3 -I -B -c 'import gzip,sys; sys.exit(0 if gzip.open(sys.argv[1]).read()==open(sys.argv[2],"rb").read() else 1)' "$w/o/big.txt.gz" "$w/big.txt"; } || bad="$bad whole"
  { printf 'head1\nhead2\n'; python3 -I -B -c 'print("pad line of the stream\n"*9000)'; printf 'MIDDLE-DECISION-MARK parser chose X\n'; python3 -I -B -c 'print("pad line of the stream\n"*9000)'; printf 'tail\n'; } >"$w/s.txt"
  python3 -I -B "$lib/keepcell.py" "$w/s.txt" "$w/o/s.stream.txt" 65536 2>/dev/null
  { ! grep -q MIDDLE-DECISION-MARK "$w/o/s.stream.txt" && python3 -I -B -c 'import gzip,sys; sys.exit(0 if gzip.open(sys.argv[1]).read()==open(sys.argv[2],"rb").read() else 1)' "$w/o/s.stream.txt.gz" "$w/s.txt"; } || bad="$bad stream"
  KEEPCELL_FULL_CAP=100000 python3 -I -B "$lib/keepcell.py" "$w/big.txt" "$w/o/capped.txt" 65536 2>"$w/cap.err"
  { python3 -I -B -c 'import gzip,sys; d=gzip.open(sys.argv[1]).read(); sys.exit(0 if len(d)<=100000 and d.rstrip().endswith(b"[truncated at 100000 bytes]") else 1)' "$w/o/capped.txt.gz" && grep -q 'hard cap' "$w/cap.err"; } || bad="$bad cap"
  printf 'services:\n  db:\n    environment:\n      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD:?set it}\n      API_TOKEN: ${API_TOKEN}\n' >"$w/i.txt"
  python3 -I -B "$lib/keepcell.py" "$w/i.txt" "$w/o/i.txt"
  { grep -qF 'POSTGRES_PASSWORD: ${POSTGRES_PASSWORD:?[REDACTED]}' "$w/o/i.txt" && grep -qF 'API_TOKEN: ${API_TOKEN}' "$w/o/i.txt" && ! grep -qF 'set it' "$w/o/i.txt"; } || bad="$bad interp"
  printf 'A: ${X:?%s}\nB: ${X?%s}\nC: ${X:?abc%s\nD: ${X:-%s}\nPOSTGRES_PASSWORD: %s\nDB_PASSWORD=${DB_PASSWORD:-%s}\nE_PASSWORD: ${X}%s\nF: ${PW:-hunter2}\nG: ${PW:-abc def}\nH: ${A:-${B}%s}\n' \
    "$pw" "$pw" "$pw" "$pw$pw$pw" "$pw" "$pw" "tail-$pw" "$pw" >"$w/l.txt"
  python3 -I -B -c 'import sys; sys.stdout.write("U: ${X:?" + "a1B2" * 75 + "\nnext: ok\n")' >>"$w/l.txt"
  python3 -I -B "$lib/keepcell.py" "$w/l.txt" "$w/o/l.txt"
  { ! grep -qF "$pw" "$w/o/l.txt" && ! grep -q 'hunter2\|abc def\|a1B2' "$w/o/l.txt" && grep -qF 'A: ${X:?[REDACTED]}' "$w/o/l.txt" && grep -qF 'B: ${X?[REDACTED]}' "$w/o/l.txt" \
    && grep -qF 'F: ${PW:-[REDACTED]}' "$w/o/l.txt" && grep -qF 'U: ${X:?[REDACTED]}' "$w/o/l.txt" && grep -qF 'next: ok' "$w/o/l.txt"; } || bad="$bad literal"
  printf 'a_key: %s\nnext: x\r\nz: y\n' "$pw" >"$w/n.txt"
  python3 -I -B -c 'import json,sys; sys.stdout.write(json.dumps({"t": open(sys.argv[1], newline="").read()}) + "\n")' "$w/n.txt" >"$w/n.json"
  python3 -I -B "$lib/keepcell.py" "$w/n.txt" "$w/o/n.txt"; python3 -I -B "$lib/keepcell.py" "$w/n.json" "$w/o/n.json"
  { [[ "$(od -c <"$w/o/n.txt" | tr -d ' \n')" == "$(printf 'a_key: [REDACTED]\nnext: x\r\nz: y\n' | od -c | tr -d ' \n')" ]] \
    && grep -qF 'a_key: [REDACTED]\nnext: x\r\nz: y' "$w/o/n.json" && ! grep -qF "$pw" "$w/o/n.json"; } || bad="$bad newline"
  printf 'a_key: Hunt\\\\ner2xyzQ\nb_key: Hunt\\\\\\\\ner3xyzQ\n' >"$w/e.txt"   # a secret with an escaped backslash then n, raw (2 and 4 backslashes): value, never a terminator
  python3 -I -B -c 'import json,sys; sys.stdout.write(json.dumps({"t": "a_key: Hunt" + chr(92) + "ner2xyzQ\nnext: x"}) + "\n")' >"$w/e.json"   # JSON of a value holding ONE real backslash: `\\n` on the wire
  python3 -I -B "$lib/keepcell.py" "$w/e.txt" "$w/o/e.txt"; python3 -I -B "$lib/keepcell.py" "$w/e.json" "$w/o/e.json"
  { ! grep -q 'er2xyzQ\|er3xyzQ' "$w/o/e.txt" "$w/o/e.json" && grep -qF 'a_key: [REDACTED]' "$w/o/e.txt" && grep -qF 'b_key: [REDACTED]' "$w/o/e.txt" \
    && grep -qF 'a_key: [REDACTED]\nnext: x' "$w/o/e.json"; } || bad="$bad newline"
  echo "${bad# }"
}
kp="$(kpev "$here/lib" "$tmp/kpev-ctl" 2>&1)"; note "7kc keepcell.py: a 200 KB answer and a stream with a middle section are kept whole (gunzip byte-identical), the 8 MiB hard cap writes a marker and a stderr line, \${VAR:?msg} / \${VAR} survive, a literal password (also as a \${VAR:-default}) is still redacted" "$([[ -z "$kp" ]] && echo 0 || echo 1)" "failing: $kp"
kpevmut() { # kpevmut <id> <sed> <want id>
  local m="$tmp/kpev-mut-$1" out
  rm -rf "$m"; mkdir -p "$m/lib"; cp -R "$here/lib/." "$m/lib/"
  sed -i.bak "$2" "$m/lib/keepcell.py"; rm -f "$m/lib/keepcell.py.bak"
  if cmp -s "$here/lib/keepcell.py" "$m/lib/keepcell.py"; then note "7$1 mutation applied" 1 "sed changed nothing"; return; fi
  out="$(kpev "$m/lib" "$m/w" 2>&1)"; if [[ "$out" == *"$3"* ]]; then r=0; else r=1; fi; note "7$1 mutant RED on '$3'" "$r" "got: $out"
}
kpevmut kd 's|        if full is not None:|        if False:|' whole
kpevmut ke 's|        out.append("\[REDACTED\]}")|        out.append(text[m.end():j] + "}")|' literal
kpevmut kg 's|        while j < n and text\[j\] != "\\n":|        while False:|' literal
kpevmut kh 's|    text = _interp_scrub(text)||' literal
kpevmut ki 's|VARREF.fullmatch(val) or _cmdsubst|_cmdsubst|' interp
kpevmut kj 's| or REDREF.fullmatch(val)||' interp
kpevmut kn 's|(?<!\\\\)(?:\\\\\\\\)\*||g' newline
kpevmut kf 's|if len(full) > fcap:|if False:|' cap
