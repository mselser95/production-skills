#!/usr/bin/env python3
"""card-lint.py -- lint a decision-card tree against prod-architect/cards/SCHEMA.md.

usage: python3 -I -B card-lint.py CARDS_DIR (--index TSV | --no-index) [--also DIR]... [--modules DIR]
  --index TSV    cite index; first column = id (ddia2:ch03, paper:<id>); every cite must be a row
  --no-index     explicit opt-out of the index check (without one of the two the lint FAILS)
  --also DIR     extra cards dir whose ids satisfy related/superseded_by links (repeatable)
  --dump         also print one "CARD<TAB>id<TAB>cites<TAB>tools<TAB>superseded_by<TAB>header_cite<TAB>bullet_cites<TAB>bullet_hashes<TAB>decision_tools" line per card of
                 CARDS_DIR (comma-joined; cites = header cite + Choose/Avoid cites, base before the first '.'; tools = header,
                 [tools:] and Alternatives ids; decision_tools = header and Choose-bullet [tools:] ids only; header_cite = the header cite's base; bullet_cites = src:N, N = distinct
                 Choose/Avoid/Failure-modes bullets citing src)
  Library-wide [own:] checks over CARDS_DIR (rules in SCHEMA.md "Reasons"): no tail of >= 4 words shared by more than
  TAIL_MAX reasons, and filler reasons capped by '# max-filler: N' in CARDS_DIR/ratchet.tsv (absent = 0).
  CARD_LINT_ROOT (env)  repo root that a bench: row's harness/results paths resolve under (default: the repo of this script)
  --modules DIR  module tree (default: <repo>/prod-new/modules); ids are read from each module.json
Always prints one summary line ("card-lint: N ok" / "card-lint: N findings"); exit 0 only with no finding, 1 findings, 2 refused (usage, unreadable or
missing index, no cards, no modules, an internal error): nothing was checked, which is never a pass.
"""
import hashlib, json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ID_RE = re.compile(r"^[a-z0-9][a-z0-9-]*$")
CITE_RE = re.compile(r"^(ddia(\d):ch\d{2}(\.[A-Za-z0-9-]+)?|paper:[a-z0-9][a-z0-9-]*|doc:[a-z0-9][a-z0-9-]*|bench:[a-z0-9][a-z0-9-]*)$")
# doc: rows of the index (vendor / official documentation): id, title, vendor, version, url, accessed, section, authoritative_for, figure
DOC_COLS = ["id", "title", "vendor", "version", "url", "accessed", "section", "authoritative_for", "figure"]
# bench: rows (a measurement this repo ran): the harness and results file are repo paths; the results file must hold `statistic = figure`
BENCH_COLS = ["id", "title", "harness", "results", "seed", "statistic", "scope", "authoritative_for", "figure"]
BENCH_PATH_RE = re.compile(r"^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$")
DOC_URL_RE = re.compile(r"^https://[^\s/]+\.[^\s/]+/\S*$")
DOC_DATE_RE = re.compile(r"^20\d\d-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$")
KEYS_REQ = ["id", "cite", "evidence", "thresholds", "decision", "tools", "related"]
THRESHOLDS = {"stated", "derived"}
KEYS_OPT = ["edition", "superseded_by", "alternatives"]
EVIDENCE = {"strong", "moderate", "anecdotal", "contested"}
SECTIONS = ["When", "Choose", "Avoid", "Trade-offs", "Failure modes", "Alternatives"]
ALLOWED_NON_CARDS = {"SCHEMA.md", "index.tsv", "coverage-ledger.tsv", "ratchet.tsv"}
MAX_QUOTE_WORDS = 25
# A ``` fence tagged with one of LANGS is CODE: at most MAX_CODE_LINES lines, and it may carry only a bounded amount
# of natural language: alphabetic tokens of 2+ letters found in (a) comments, (b) string literals ('', "", ``, sql
# $$..$$, sh/ruby heredocs) and (c) yaml/ini/toml scalar VALUES of 4+ such words, whatever punctuation the line holds.
# At most MAX_UNIT_WORDS in one comment line / literal / value and MAX_FENCE_WORDS in the fence. Keys, identifiers and
# keywords are not counted. The lint bounds the prose a fence can carry; originality stays a review duty.
# Every other fence (untagged, text, unknown tag, ~~~), indented code block and HTML comment is a quoted span.
LANGS = {"yaml", "json", "toml", "sql", "sh", "bash", "go", "rust", "python", "js", "ts", "java", "kotlin", "cs",
         "php", "ruby", "elixir", "cpp", "scala", "promql", "hcl", "proto", "dockerfile", "ini"}
MAX_CODE_LINES, MAX_UNIT_WORDS, MAX_FENCE_WORDS = 40, 10, 60
LINE_COMMENT = {"#": {"yaml", "toml", "sh", "bash", "python", "ruby", "elixir", "hcl", "dockerfile", "ini", "promql"},
                "//": {"go", "rust", "js", "ts", "java", "kotlin", "cs", "php", "cpp", "scala", "proto", "hcl"},
                "--": {"sql"}, ";": {"ini"}}
BLOCK_COMMENT = {"go", "rust", "js", "ts", "java", "kotlin", "cs", "php", "cpp", "scala", "proto", "hcl", "sql"}
HEREDOC_LANGS = {"sh", "bash", "ruby"}
VALUE_LANGS = {"yaml", "ini", "toml"}
WORD_RE = re.compile(r"[A-Za-z]{2,}")
# A line outside comments and literals with >= PROSE_DISTINCT distinct words of FUNCTION_WORDS is a prose line: all its
# words count toward the fence total. The list leaves out and/or/in/on/as/by/is/with/not/if/when (code keywords).
FUNCTION_WORDS = set("the a an of that this these those it its are was were be been which to for from their there "
                     "than because should would can will you we".split())
PROSE_DISTINCT = 3
# yaml/ini/toml values count (all of them) when they hold >= VALUE_MIN_WORDS words of 3+ letters.
VALUE_MIN_WORDS = 2
# Per card: at most MAX_CARD_FENCES fences and MAX_CARD_WORDS natural-language words across its code fences.
MAX_CARD_FENCES, MAX_CARD_WORDS = 3, 120
HEREDOC_RE = re.compile(r"<<-?[ \t]*['\"]?(\w+)['\"]?[^\n]*\n(.*?)^[ \t]*\1[ \t]*$", re.S | re.M)
VALUE_RE = re.compile(r"^\s*(?:-\s+)?(?:[\w.\-/]+\s*[:=]\s*)?(.*)$")
FENCE_RE = re.compile(r"^(?P<f>```|~~~)(?P<info>[^\n]*)\n(?P<code>.*?)(?:^(?P=f)[ \t]*$|\Z)", re.M | re.S)
# Applicability: a Scale line needs a digit or one of these comparison words (unless n/a with a reason).
COMPARE_RE = re.compile(r"\d|\b(above|below|over|under|more than|less than|at least|at most|exceeds?|beyond|per)\b", re.I)
# Contract the skill promises (prod-architect SKILL.md: "numbers ... and reversal triggers"): the Scale line holds a DIGIT
# (n/a with a reason aside) and Trade-offs holds a `Reversal trigger:` line (bullet or plain) naming a measured value
# (a digit outside brackets) and its source, a [cite:] or an [own: 5+ words] (an assumption, said so).
REVERSAL_RE = re.compile(r"^[ \t]*(?:[-*][ \t]+)?Reversal trigger:[ \t]*(.*)$", re.M)
PLACEHOLDER_RE = re.compile(r"^(n/a|tbd|todo|none|-)(?![\w])[\s.:\-\u2014]*(.*)$", re.I | re.S)
BULLET_CITE_RE = re.compile(r"\[cite:\s*([^\s\]§]+)(?:\s*§[^\]]*)?\]")
BULLET_OWN_RE = re.compile(r"\[own:\s*([^\]]*)\]")
BULLET_TOOLS_RE = re.compile(r"\[tools:\s*([^\]]*)\]")
SPAN_RES = [
    re.compile(r'"([^"]+)"'), re.compile(r"\u201c([^\u201d]+)\u201d"),
    re.compile(r"(?<!\w)'([^']+)'(?!\w)"), re.compile(r"`([^`]+)`"),
    re.compile(r"(?<![\w*])\*(?![\s*])(.+?)(?<![\s*])\*(?![\w*])", re.S),
    re.compile(r"(?<!\w)_(?!\s)(.+?)(?<!\s)_(?!\w)", re.S),
]


def module_ids(root, findings):
    """The ONE reader of module ids (the coverage gate imports it): a dir without module.json, an id other than the
    dir name, and two dirs with one id are findings."""
    ids = set()
    if not os.path.isdir(root):
        return None
    for d in sorted(os.listdir(root)):
        if not os.path.isdir(os.path.join(root, d)):
            continue
        p = os.path.join(root, d, "module.json")
        if not os.path.isfile(p):
            findings.append("%s: module dir without module.json" % os.path.join(root, d))
            continue
        try:
            with open(p, encoding="utf-8") as f:
                mid = json.load(f)["id"]
        except (ValueError, KeyError, TypeError, OSError):
            findings.append("%s: module.json unreadable or without id" % p)
            continue
        if mid != d:
            findings.append("%s: module id %r differs from its dir name %s" % (p, mid, d))
        if mid in ids:
            findings.append("%s: duplicate module id %s" % (p, mid))
        ids.add(mid)
    return ids


def walk(top, findings):
    """yield (relpath, abspath) of every card; report every non-card file, symlink."""
    for root, dirs, files in os.walk(top, followlinks=False):
        dirs.sort()
        for dn in list(dirs):
            if os.path.islink(os.path.join(root, dn)):
                findings.append("%s: symlink" % os.path.relpath(os.path.join(root, dn), top))
                dirs.remove(dn)
        for f in sorted(files):
            if f.startswith("."):  # dotfiles (editor swap/temp files) are not cards, but never silent
                if f.endswith(".md"):
                    print("NOTE skipped dotfile %s" % os.path.relpath(os.path.join(root, f), top), file=sys.stderr)
                continue
            p = os.path.join(root, f)
            rel = os.path.relpath(p, top)
            if os.path.islink(p):
                findings.append("%s: symlink" % rel)
            elif f in ALLOWED_NON_CARDS and (f == "SCHEMA.md" or root == top):
                continue
            elif f.endswith(".md"):
                yield rel, p
            else:
                findings.append("%s: not a card (only *.md, SCHEMA.md, and at the top of the cards dir index.tsv, coverage-ledger.tsv allowed)" % rel)


def parse(text, rel, findings):
    lines = text.split("\n")
    if lines[0].strip() != "---" or "---" not in [x.strip() for x in lines[1:]]:
        findings.append("%s: no or unterminated header" % rel)
        return None, ""
    end = [x.strip() for x in lines].index("---", 1)
    hdr = {}
    for ln in lines[1:end]:
        if not ln.strip():
            continue
        if ":" not in ln:
            findings.append("%s: malformed header line %r" % (rel, ln[:40]))
            continue
        k, v = ln.split(":", 1)
        k = k.strip()
        if k in hdr:
            findings.append("%s: repeated key %s" % (rel, k))
        elif k not in KEYS_REQ + KEYS_OPT:
            findings.append("%s: unknown key %s" % (rel, k))
        elif "\t" in v:
            findings.append("%s: tab inside header value of %s" % (rel, k))
        else:
            hdr[k] = v.strip()
    return hdr, "\n".join(lines[end + 1:])


DUMP = []
OWNS = []  # (card path, reason) of every [own: ...] in the linted cards, for the library-wide checks
# Tripwire against MASS padding, not proof of quality: a clause of >= TAIL_MIN words that starts (head) or ends (tail) more than
# TAIL_MAX [own:] reasons is repeated text. Measured on the 69 cards when this landed: max 10 for a 3-word tail, 7 for a head.
TAIL_MIN, TAIL_MAX = 3, 10
RATCHET_FILE = "ratchet.tsv"
# FILLER: after removing numbers and units, a reason that is SOLELY one of these stock label phrases (the ones measured on the
# cards when the rule landed) names a status, not a reason. A stated assumption or a derivation in words is never filler; a
# reworded label is NOT caught (the technical review is the control).
FILLER_PHRASES = [
    "the 20 to 1 ratio and the budget are planning heuristics", "both figures are planning heuristics, not from a source",
    "planning figure tuned per workload", "planning guidance, not a sourced figure", "planning heuristic, tune per workload",
    "planning figures, not from a source", "sequencing rule from our design practice", "reversal rule from operating practice",
    "ordering rule from operating practice", "threshold is our heuristic", "the checklist is our review practice",
    "alert threshold is our heuristic", "planning condition, not a source figure", "operating practice from past incidents",
    "risk rule from operating practice", "thresholds are our heuristics", "planning threshold chosen by this card",
    "both figures are planning heuristics", "planning rule, not a measured limit", "the budget is the trigger",
    "alert window is our heuristic", "exhaustion-first rule is our practice", "sequencing rule derived from operating practice",
    "planning heuristic, not a measured limit", "trigger rule from our review practice", "standard pattern from operating practice",
    "retention rule from operating practice"]
UNIT_WORDS = set("""ms msec millisecond milliseconds s sec secs second seconds us ns x k m g kb mb gb tb rps qps hz pct percent
min mins minute minutes h hr hrs hour hours day days week weeks month months year years byte bytes b""".split())
NUM_RE = re.compile(r"^[x\u00d7*]?[\d.%,]+[a-z%]*$")
ARITH_RE = re.compile(r"(\d+(?:\.\d+)?)\s*([x\u00d7*/+-])\s*(\d+(?:\.\d+)?)")


def card_refs(hdr, body, mids):
    cites, tools, dtools = [], [], []
    def add(lst, x):
        if x and x not in lst:
            lst.append(x)
    add(cites, hdr.get("cite", "").split(".")[0])
    for t in csv(hdr.get("tools", "")):
        if t != "none":  # the explicit "no template applies" marker names no module
            add(tools, t)
            add(dtools, t)
    sec = sections(body)
    for s in ("Choose", "Avoid"):
        for b in (bullets(sec[s]) if sec[s] else []):
            for c in BULLET_CITE_RE.findall(b):
                add(cites, c.split(".")[0])
            for tl in BULLET_TOOLS_RE.findall(b):
                for t in csv(tl):
                    add(tools, t)
                    if s == "Choose":  # a tool on an Avoid bullet is what NOT to use there: it is no implementation of the choice
                        add(dtools, t)
    if sec["Alternatives"]:
        for b in bullets(sec["Alternatives"]):
            for m in sorted(mids):
                if re.search(r"(?<![\w-])%s(?![\w-])" % re.escape(m), b):
                    add(tools, m)
    return cites, tools, dtools


def decision_bullets(body):
    """[(sha1 of the normalised bullet text, sorted cite bases)] of the card's decision bullets (Choose/Avoid/Failure modes), an
    identical bullet once. Text struck through (~~...~~), in backticks or in double quotes is not a claim: its cites never count.
    Alternatives, Trade-offs and When never count."""
    sec, out, seen = sections(body), [], set()
    for s in ("Choose", "Avoid", "Failure modes"):
        for b in (bullets(sec[s]) if sec[s] else []):
            key = re.sub(r"\s+", " ", b.strip().lower())
            if key in seen:
                continue
            seen.add(key)
            live = re.sub(r"~~.*?~~|`[^`]*`|\"[^\"]*\"|\u201c[^\u201d]*\u201d", "", b, flags=re.S)
            cs = sorted({c.split(".")[0] for c in BULLET_CITE_RE.findall(live)})
            out.append((hashlib.sha1(key.encode("utf-8")).hexdigest()[:12], cs))
    return out


def decision_cites(body):
    """src -> number of distinct decision bullets citing it (once per bullet whatever the number of tags)."""
    n = {}
    for _, cs in decision_bullets(body):
        for c in cs:
            n[c] = n.get(c, 0) + 1
    return n


def _norm(reason):
    toks = re.findall(r"[a-z0-9][a-z0-9%.,'-]*", reason.lower())
    toks = [t.strip(".,'-") for t in toks]
    return " ".join(t for t in toks if t and t not in UNIT_WORDS and not NUM_RE.match(t))


FILLER_SET = {_norm(p) for p in FILLER_PHRASES}


def has_arithmetic(reason):
    """two operands and an operator that changes the value: not x1, +0, -0, /1 (1x5 and 0+5 are the same trick)."""
    for m in ARITH_RE.finditer(reason):
        a, op, b = float(m.group(1)), m.group(2), float(m.group(3))
        if op in "x\u00d7*" and (a == 1 or b == 1):
            continue
        if op in "+-" and (a == 0 or b == 0):
            continue
        if op == "/" and b == 1:
            continue
        return True
    return False


# BANNED FILLER (deterministic, no model): text that carries no content must not buy the length minimums (an [own:] reason of 5+
# words, an Alternatives explanation of 10+). Four classes: a stock phrase, lorem ipsum, a run of one word 3+ times, and a sentence
# repeated within the card. Flagged text is removed before words are counted, and it is a finding in its own right.
FILLER_BANNED = ["it is important to note", "it is worth noting", "it should be noted", "needless to say", "as mentioned above",
                 "as stated above", "as previously mentioned", "in order to", "lorem ipsum", "dolor sit amet", "consectetur adipiscing"]
FILLER_PHRASE_RE = re.compile(r"(?<![\w-])(?:%s)(?![\w-])" % "|".join(re.escape(x).replace(r"\ ", r"\s+") for x in FILLER_BANNED), re.I)
FILLER_RUN_RE = re.compile(r"(?<![\w-])([A-Za-z]{2,})(?:\s+\1){2,}(?![\w-])", re.I)
FILLER_SENT_MIN = 4
SENT_SPLIT_RE = re.compile(r"(?<=[.!?])\s+|\n+")


def filler_strip(text):
    """text with every banned phrase and every run of one repeated word removed (what is left is what counts as content)."""
    return FILLER_RUN_RE.sub(" ", FILLER_PHRASE_RE.sub(" ", text))


def content_words(text, seen=None):
    """words that count toward a length minimum: none from banned filler, none from a sentence already seen in this card."""
    out = 0
    for sent in SENT_SPLIT_RE.split(filler_strip(text)):
        w = sent.split()
        key = sent_key(sent)
        if seen is not None and len(w) >= FILLER_SENT_MIN:
            if key in seen:
                continue
            seen.add(key)
        out += len(w)
    return out


TAG_RE = re.compile(r"\[(?:cite|tools|own):[^\]]*\]")  # [own:] reasons repeat legitimately (4 cards at calibration): the library-wide tail check owns them


def sent_key(sent):
    """a sentence's identity: lower-case words only, [cite:] / [tools:] tags dropped (a tag is a citation or a reason, not prose)."""
    return " ".join(re.findall(r"[a-z0-9]+", TAG_RE.sub(" ", sent).lower()))


def filler_findings(body):
    """-> [message]: one per filler hit in a card body (code fences are skipped: their prose is bounded by code_findings)."""
    prose = FENCE_RE.sub("\n", body)
    res = []
    for m in FILLER_PHRASE_RE.finditer(prose):
        res.append("filler phrase '%s' carries no content" % " ".join(m.group(0).lower().split()))
    for m in FILLER_RUN_RE.finditer(prose):
        res.append("filler: the word '%s' repeated %d times in a row" % (m.group(1).lower(), len(m.group(0).split())))
    seen = set()
    for sent in SENT_SPLIT_RE.split(prose):
        key = sent_key(sent)
        if len(key.split()) >= FILLER_SENT_MIN:
            if key in seen:
                res.append("filler: sentence repeated within the card: %s" % sent.strip()[:50])
            seen.add(key)
    return res


def is_filler(reason):
    return not has_arithmetic(reason) and _norm(reason) in FILLER_SET


def read_ratchet(path):
    """-> (values {max-key: int}, raises [(key, old, new, reason)], errors). Duplicate keys, non-digits, absurd values and a
    malformed raise line are errors. A missing file is empty, not an error."""
    vals, raises, errs = {}, [], []
    try:
        lines = open(path, encoding="utf-8").read().split("\n")
    except OSError:
        return vals, raises, errs
    for n, l in enumerate(lines, 1):
        m = re.match(r"^#\s*(max-[a-z-]+):\s*(.*?)\s*$", l)
        if m:
            k, v = m.groups()
            if not re.fullmatch(r"\d{1,6}", v):
                errs.append("%s line %d: %s value %r is not a number of at most 6 digits" % (os.path.basename(path), n, k, v))
            elif k in vals:
                errs.append("%s line %d: duplicate key %s" % (os.path.basename(path), n, k))
            else:
                vals[k] = int(v)
            continue
        if re.match(r"^#\s*raise:", l):
            m = re.match(r"^#\s*raise:\s*(max-[a-z-]+)\s+(\d+)->(\d+)\s+(.*?)\s*$", l)
            if not m or len(m.group(4).split()) < 5:
                errs.append("%s line %d: a raise line is '# raise: <key> <old>-><new> <reason of 5+ words>'" % (os.path.basename(path), n))
            else:
                raises.append((m.group(1), int(m.group(2)), int(m.group(3)), m.group(4)))
    return vals, raises, errs


NEAR_COPY_MAX = 0.6  # measured max pair share on the 69 cards when this landed: 0.08
def near_copy_check(parsed, findings):
    """A card must not share more than NEAR_COPY_MAX of its decision bullets (tags stripped, identical or within 2 words) with ONE
    other card: copying a card under a new id, or adding a word to every bullet, is not a new card. Tripwire, not a proof."""
    from collections import Counter
    bl = []  # per card: (rel, [(nwords, frozenset)])
    ids = [(h.get("id", ""), h.get("superseded_by", "")) for _, h, _ in parsed]  # per card: (id, superseded_by)
    for rel, hdr, body in parsed:
        sec, L = sections(body), []
        for s in ("Choose", "Avoid", "Failure modes"):
            for b in (bullets(sec[s]) if sec[s] else []):
                w = re.findall(r"[a-z0-9]+", re.sub(r"\[(?:cite|own|tools):[^\]]*\]", "", b).lower())
                if len(w) >= 5:
                    L.append((len(w), frozenset(w)))
        bl.append((rel, L))
    post = {}
    for ci, (_, L) in enumerate(bl):
        for bi, (_, S) in enumerate(L):
            for w in S:
                post.setdefault(w, []).append((ci, bi))
    for ci, (rel, L) in enumerate(bl):
        if len(L) < 3:
            continue
        hit = {}
        for bi, (n, S) in enumerate(L):
            cnt = Counter(x for w in S if len(post[w]) <= 30 for x in post[w] if x[0] != ci)
            for (cj, bj), c in cnt.items():
                if c * 2 >= n and abs(bl[cj][1][bj][0] - n) <= 2 and len(S ^ bl[cj][1][bj][1]) <= 4:
                    hit.setdefault(cj, set()).add(bi)
        for cj, bis in sorted(hit.items()):
            if (ids[ci][1] and ids[ci][1] == ids[cj][0]) or (ids[cj][1] and ids[cj][1] == ids[ci][0]):
                continue  # a superseded card and its named successor resemble each other by design: only THAT pair is exempt
            if len(bis) > NEAR_COPY_MAX * len(L):
                findings.append("%s: %d of %d decision bullets are identical or within 2 words of bullets of %s (%d%%, max %d%%): "
                                "a near copy of another card covers nothing, write the card's own claims" % (rel, len(bis), len(L), bl[cj][0], 100 * len(bis) // len(L), int(NEAR_COPY_MAX * 100)))


def library_own_checks(top, parsed, findings):
    vals, _, errs = read_ratchet(os.path.join(top, RATCHET_FILE))
    findings.extend(errs)
    ends, starts, filler = {}, {}, []
    for rel, o in OWNS:
        w = [x.rstrip(".,'-") for x in re.findall(r"[a-z0-9][a-z0-9%.'/-]*", o.lower())]
        for k in range(TAIL_MIN, len(w) + 1):
            ends.setdefault(" ".join(w[-k:]), []).append(rel)
            starts.setdefault(" ".join(w[:k]), []).append(rel)
        if is_filler(o):
            filler.append((rel, o))
    for table, what, shape in ((ends, "tail", lambda p, t: p.endswith(" " + t)), (starts, "head", lambda p, t: p.startswith(t + " "))):
        shown = []
        for t in sorted(table, key=lambda x: (-len(x.split()), x)):
            c = len(table[t])
            if c > TAIL_MAX and not any(shape(p, t) and n == c for p, n in shown):
                shown.append((t, c))
                findings.append("[own:] reasons: the %s '%s' %s %d reasons (max %d), in %s: a clause repeated verbatim is padding, "
                                "not a reason; write each reason for its own claim" % (what, t, "ends" if what == "tail" else "starts", c, TAIL_MAX,
                                                                                    ", ".join(sorted(set(table[t]))[:4])))
    mx = vals.get("max-filler", 0)
    if len(filler) > mx:
        for rel, o in filler:
            findings.append("%s: [own: %s] is filler: a real reason is arithmetic (two operands and an operator that changes the "
                            "value, e.g. 30 x 24), a mechanism (what breaks and why), or a stated assumption (assuming X); "
                            "a stock label such as 'planning heuristic' names the status, not the reason" % (rel, o))
        findings.append("[own:] filler reasons: %d, ratchet max-filler in ratchet.tsv allows %d (it may fall, never rise)" % (len(filler), mx))
    elif len(filler) < mx:
        sys.stderr.write("NOTE filler reasons fell to %d: lower max-filler in ratchet.tsv from %d to lock the gain\n" % (len(filler), mx))
    unb = sorted(rel for rel, hdr, body in parsed if hdr.get("cite", "").split(".")[0] not in decision_cites(body))
    mu = vals.get("max-header-unbacked", 0)
    sys.stderr.write("card-lint ratchets: filler %d (max %d), header-unbacked %d (max %d)\n" % (len(filler), mx, len(unb), mu))
    if len(unb) > mu:
        for rel in unb:
            findings.append("%s: header cite %s is not cited by any Choose/Avoid/Failure-modes bullet of the same card: a header source "
                            "the card never uses is a label, not a basis" % (rel, [h for r, h, b in parsed if r == rel][0].get("cite", "")))
        findings.append("header-unbacked cards: %d, ratchet max-header-unbacked in ratchet.tsv allows %d (it may fall, never rise)" % (len(unb), mu))
    elif len(unb) < mu:
        sys.stderr.write("NOTE header-unbacked cards fell to %d: lower max-header-unbacked in ratchet.tsv from %d\n" % (len(unb), mu))


def csv(v):
    return [x.strip() for x in v.split(",") if x.strip()]


def quote_spans(body):
    out = []
    for m in FENCE_RE.finditer(body):
        tag = m.group("info").strip().split(" ")[0]
        if not (m.group("f") == "```" and tag in LANGS):
            out.append(m.group("code"))
    body = FENCE_RE.sub("\n", body)
    out += re.findall(r"<!--(.*?)-->", body, re.S)
    cur, prev_blank = [], True
    for ln in body.split("\n") + ["x"]:
        if not ln.strip():
            prev_blank = True
        elif re.match(r"^( {4}|\t)(?![ \t]*[-*] )", ln) and (cur or prev_blank):
            cur.append(ln.strip()); prev_blank = False
        elif re.match(r"^( {4}|\t)", ln):
            prev_blank = False
        else:
            if cur:
                out.append(" ".join(cur)); cur = []
            prev_blank = False
    block = []
    for ln in body.split("\n") + ["", "x"]:
        s = ln.strip()
        if s.startswith(">"):
            block.append(s[1:])
        elif not s and block:
            continue  # blank line between blocks: one span
        elif block:
            out.append(" ".join(block))
            block = []
    flat = body  # the span classes are multi-line already
    for r in SPAN_RES:
        out += [m.group(1) for m in r.finditer(flat)]
    return out


def fence_units(tag, code):
    """(kind, natural-language word count) per comment line, literal and scalar value of one tagged fence."""
    units = []
    wc = lambda t: len(WORD_RE.findall(t))  # _ and - are not letters: they already split tokens
    if tag == "sql":
        units += [("literal", wc(m)) for m in re.findall(r"\$\$(.*?)\$\$", code, re.S)]
        code = re.sub(r"\$\$.*?\$\$", " ", code, flags=re.S)
    if tag in HEREDOC_LANGS:
        units += [("heredoc", wc(m.group(2))) for m in HEREDOC_RE.finditer(code)]
        code = HEREDOC_RE.sub("\n", code)
    if tag in BLOCK_COMMENT:
        for m in re.findall(r"/\*(.*?)\*/", code, re.S):
            units += [("comment", wc(x)) for x in m.split("\n")]
        code = re.sub(r"/\*.*?\*/", " ", code, flags=re.S)
    markers = [mk for mk, langs in LINE_COMMENT.items() if tag in langs]
    for ln in code.split("\n"):
        q, lit, com, out, i = None, "", "", "", 0
        while i < len(ln):
            c = ln[i]
            if q:
                if c == "\\":
                    lit += ln[i:i + 2]; i += 2
                elif c == q:
                    units.append(("literal", wc(lit))); q, lit = None, ""; i += 1
                else:
                    lit += c; i += 1
                continue
            mk = next((m for m in markers if ln.startswith(m, i) and (m not in ("#", ";") or i == 0 or ln[i - 1].isspace())), None)
            if mk:
                com = ln[i + len(mk):]
                break
            if c in "'\"`":
                q = c
            else:
                out += c
            i += 1
        if q:
            units.append(("literal", wc(lit)))
        if com:
            units.append(("comment", wc(com)))
        toks = re.findall(r"[A-Za-z]+", out)
        val = VALUE_RE.match(out).group(1) if tag in VALUE_LANGS else ""
        if len({t.lower() for t in toks} & FUNCTION_WORDS) >= PROSE_DISTINCT:
            units.append(("value" if tag in VALUE_LANGS else "prose", wc(out)))
        elif val and len([t for t in re.findall(r"[A-Za-z]+", val) if len(t) >= 3]) >= VALUE_MIN_WORDS:
            units.append(("value", wc(val)))
    return units


def code_findings(body):
    res, card_total = [], 0
    for m in FENCE_RE.finditer(body):
        tag = m.group("info").strip().split(" ")[0]
        if m.group("f") != "```" or tag not in LANGS:
            continue
        lines = m.group("code").rstrip("\n").split("\n")
        if len(lines) > MAX_CODE_LINES:
            res.append("code fence of %d lines (max %d)" % (len(lines), MAX_CODE_LINES))
        us = fence_units(tag, m.group("code"))
        for kind, n in us:
            if kind != "prose" and n > MAX_UNIT_WORDS:
                res.append("code fence %s of %d words (max %d in one comment, literal or value)" % (kind, n, MAX_UNIT_WORDS))
        total = sum(n for _, n in us)
        if total > MAX_FENCE_WORDS:
            res.append("code fence holds %d natural-language words (max %d)" % (total, MAX_FENCE_WORDS))
        card_total += total
    return res, card_total


def stray_lines(text):
    """non-blank lines of a bullets-only section that are neither a bullet nor an indented continuation."""
    out, cur = [], False
    for ln in text.split("\n"):
        if not ln.strip():
            cur = False
        elif re.match(r"^\s*[-*] ", ln):
            cur = True
        elif not (cur and ln[0] in " \t"):
            out.append(ln)
    return out


def sections(body):
    body = FENCE_RE.sub("\n", body)
    body = re.sub(r"<!--.*?(?:-->|\Z)", "", body, flags=re.S)  # commented-out text is not card content (cites, tools, bullets)
    res = {}
    for s in SECTIONS:
        m = re.search(r"^## %s[ \t]*\n(.*?)(?=^## |\Z)" % re.escape(s), body, re.M | re.S)
        res[s] = m.group(1) if m else None
    return res


def bullets(text):
    out, cur = [], None
    for ln in text.split("\n"):
        if re.match(r"^\s*[-*] ", ln):
            cur = [ln]
            out.append(cur)
        elif cur is not None and ln.strip():
            cur.append(ln)
        else:
            cur = None
    return [" ".join(b) for b in out]


def check_card(rel, hdr, body, ctx, findings):
    mids, index, allids = ctx
    add = lambda m: findings.append("%s: %s" % (rel, m))
    for o in BULLET_OWN_RE.findall(body):
        OWNS.append((rel, o))
    for x in filler_findings(body):
        add(x)
    stem = os.path.basename(rel)[:-3]
    cid = hdr.get("id", "")
    if not ID_RE.match(cid):
        add("bad or missing id")
    elif cid != stem:
        add("id %s differs from file name" % cid)
    for k in KEYS_REQ:
        if k not in hdr:
            add("missing field %s" % k)
    cite = hdr.get("cite", "")
    cm = CITE_RE.match(cite)
    if not cm:
        add("missing or malformed cite (ddiaN:chNN[.sec] | paper:id | doc:id | bench:id)")
    elif index is not None and cite.split(".")[0] not in index:
        add("cite %s is not a row of the index" % cite)
    if cite.startswith("ddia"):
        if "edition" not in hdr:
            add("missing field edition (required for ddia cites)")
        elif cm and hdr["edition"] != "%se" % cm.group(2):
            add("edition %s does not match cite %s" % (hdr["edition"], cite))
    if "decision" in hdr and not hdr["decision"]:
        add("missing decision")
    if "thresholds" in hdr and hdr["thresholds"] not in THRESHOLDS:
        add("thresholds %r not one of stated|derived" % hdr["thresholds"])
    if "evidence" in hdr and hdr["evidence"] not in EVIDENCE:
        add("evidence %r not one of %s" % (hdr["evidence"], "|".join(sorted(EVIDENCE))))
    tl = csv(hdr.get("tools", ""))
    if "tools" in hdr and not tl:
        add("tools is empty: list the module ids that implement the choice, or write `none` when no template applies")
    elif "none" in tl and len(tl) > 1:
        add("tools: `none` must stand alone, not beside module ids")
    for t in tl:
        if t not in mids and t != "none":
            add("unknown module id %s" % t)
    for k in ("related", "superseded_by"):
        for r in csv(hdr.get(k, "")):
            if r not in allids:
                add("broken %s link %s" % (k, r))
    sec = sections(body)
    numeric = []  # (has cite, has own, has number) per Preconditions/Scale line and Choose/Avoid bullet
    for c in BULLET_CITE_RE.findall(body):  # every [cite:] anywhere in the card, one check
        if not CITE_RE.match(c) or (index is not None and c.split(".")[0] not in index):
            add("cite %s unknown" % c)
    for s in SECTIONS:
        if sec[s] is None or not sec[s].strip():
            add("missing or empty section '%s'" % s)
    if sec["Trade-offs"] and sec["Trade-offs"].strip():
        rts = REVERSAL_RE.findall(sec["Trade-offs"])
        if not rts:
            add("Trade-offs has no 'Reversal trigger:' line (the measured value at which the decision flips)")
        for r in rts:
            rc = re.sub(r"\[[^\]]*\]", "", r)
            if not re.search(r"\d", rc):
                add("Reversal trigger names no numeric threshold: %s" % r.strip()[:40])
            ro = BULLET_OWN_RE.findall(r)
            if not BULLET_CITE_RE.search(r) and not ro:
                add("Reversal trigger has neither [cite: ...] nor [own: ...]: %s" % r.strip()[:40])
            for o in ro:
                if content_words(o) < 5:
                    add("Reversal trigger [own: ...] reason under 5 words")
    if sec["When"]:
        for key in ("Preconditions", "Scale"):
            m = re.search(r"^\s*%s:[ \t]*(.*)$" % key, sec["When"], re.M)
            v = m.group(1).strip() if m else ""
            ph = PLACEHOLDER_RE.match(v)
            vc = re.sub(r"\[[^\]]*\]", "", v)
            owns = BULLET_OWN_RE.findall(v)
            if not v:
                add("When needs a non-empty '%s:' line" % key)
            elif ph:
                if content_words(ph.group(2)) < 5:
                    add("When '%s: %s' needs a reason of 5+ words" % (key, ph.group(1)))
            elif key == "Scale" and not COMPARE_RE.search(vc):
                add("When 'Scale:' has no number or comparison word")
            elif key == "Scale" and not re.search(r"\d", vc):
                add("When 'Scale:' has no numeric threshold (a digit)")
            for o in owns:
                if content_words(o) < 5:
                    add("When '%s' [own: ...] reason under 5 words" % key)
            numeric.append((bool(BULLET_CITE_RE.search(v)), bool(owns), re.search(r"\d", vc) is not None))
            if numeric[-1][2] and not numeric[-1][0] and not owns:
                add("When '%s' has numbers but neither [cite: ...] nor [own: ...]" % key)
    for s in ("Choose", "Avoid"):
        if not sec[s]:
            continue
        bl = bullets(sec[s])
        if len(bl) < (3 if s == "Choose" else 2):
            add("section '%s' needs at least %d bullets" % (s, 3 if s == "Choose" else 2))
        for x in stray_lines(sec[s]):
            add("%s line outside a bullet: %s" % (s, x.strip()[:40]))
        for b in bl:
            cs = BULLET_CITE_RE.findall(b)
            owns = BULLET_OWN_RE.findall(b)
            if not cs and not owns:
                add("%s bullet without [cite: ...] or [own: ...]: %s" % (s, b.strip()[:40]))
            for o in owns:
                if content_words(o) < 5:
                    add("%s bullet [own: ...] reason under 5 words" % s)
            numeric.append((bool(cs), bool(owns), re.search(r"\d", re.sub(r"\[[^\]]*\]", "", b)) is not None))
            for tl in BULLET_TOOLS_RE.findall(b):
                for t in csv(tl):
                    if t not in mids:
                        add("unknown module id %s" % t)
    th = hdr.get("thresholds")
    if th == "stated" and not any(c and n for c, o, n in numeric):
        add("thresholds: stated but no numeric line carries a [cite: ...]")
    if th == "derived" and not BULLET_OWN_RE.search(body):
        add("thresholds: derived but the card carries no [own: ...] tag")
    if hdr.get("alternatives", "none") != "none" and "alternatives" in hdr:
        add("alternatives header must be 'none' or absent")
    if sec["Alternatives"] and hdr.get("alternatives") == "none":
        if content_words(sec["Alternatives"], set()) < 10:
            add("alternatives: none needs a 10+ word explanation")
    elif sec["Alternatives"]:
        bl = bullets(sec["Alternatives"])
        named = False
        if not bl:
            add("section 'Alternatives' has no bullets")
        for b in bl:
            hit = any(re.search(r"(?<![\w-])%s(?![\w-])" % re.escape(m), b) for m in mids)
            named = named or hit
            if "none in tree" not in b and not hit:
                add("Alternatives bullet names no module id or 'none in tree': %s" % b.strip()[:40])
        if bl and not named:
            add("Alternatives names no existing module id (or use 'alternatives: none')")
    cf, card_words = code_findings(body)
    for x in cf:
        add(x)
    nfences = len(FENCE_RE.findall(body))
    if nfences > MAX_CARD_FENCES:
        add("card has %d fences (max %d)" % (nfences, MAX_CARD_FENCES))
    if card_words > MAX_CARD_WORDS:
        add("card fences hold %d natural-language words (max %d)" % (card_words, MAX_CARD_WORDS))
    for q in quote_spans(body):
        w = len(q.split())
        if w > MAX_QUOTE_WORDS:
            add("quoted span of %d words (max %d)" % (w, MAX_QUOTE_WORDS))


REFUSED = []  # findings that mean "nothing was checked": exit 2, never 1


def refuse(findings, msg):
    findings.append(msg)
    REFUSED.append(msg)


def run(argv, findings):
    del OWNS[:]
    del REFUSED[:]  # one run, one library (the selftest runs many lints in one process)
    dump = False
    also, mods, args, idx, noidx, i = [], os.path.join(HERE, "..", "prod-new", "modules"), [], None, False, 0
    while i < len(argv):
        a = argv[i]
        if a in ("--also", "--modules", "--index") and i + 1 < len(argv):
            v = argv[i + 1]
            if a == "--also": also.append(v)
            elif a == "--modules": mods = v
            else: idx = v
            i += 2
        elif a == "--dump":
            dump = True; i += 1
        elif a == "--no-index":
            noidx = True; i += 1
        else:
            args.append(a); i += 1
    if len(args) != 1 or not os.path.isdir(args[0]):
        refuse(findings, "usage: card-lint.py CARDS_DIR (--index TSV | --no-index) [--also DIR] [--modules DIR]")
        return 0
    index = None
    if idx is not None:
        try:
            with open(idx, encoding="utf-8") as f:
                index = {}  # id -> the row's fields (only a doc: row's columns beyond the first are read)
                for l in f.read().split("\n"):
                    if l.strip() and not l.startswith("#"):
                        fl = [x.strip() for x in l.split("\t")]
                        index.setdefault(fl[0], fl)
                        # a paper: row with more than id+title is a full registry row: column 6 is a direct link (https URL or doi:)
                        if fl[0].startswith("paper:") and len(fl) > 2 and not (len(fl) > 5 and re.match(r"(https?://|doi:10\.)\S+$", fl[5])):
                            findings.append("index %s: paper row %s has no direct link in column 6 (https URL or doi:10.x)" % (os.path.basename(idx), fl[0]))
        except (OSError, UnicodeDecodeError):
            refuse(findings, "index %s unreadable" % idx)
            return 0
    elif not noidx:
        refuse(findings, "no cite index: pass --index TSV (or --no-index explicitly)")
    mids = module_ids(mods, findings)
    if not mids:
        refuse(findings, "no modules found under %s" % mods)
        mids = set()
    seen, parsed, n, sup = {}, [], 0, {}
    for d in [args[0]] + also:
        main = d == args[0]
        sink = findings if main else []
        for rel, p in walk(d, sink):
            try:
                with open(p, encoding="utf-8") as f:
                    text = f.read()
            except UnicodeDecodeError:
                if main:
                    n += 1
                    findings.append("%s: invalid UTF-8" % rel)
                continue
            except OSError as e:  # unreadable, or gone between the walk and the open
                if main:
                    n += 1
                    findings.append("%s: unreadable: %s" % (rel, type(e).__name__))
                    seen.setdefault(os.path.basename(rel)[:-3], rel)  # its id still exists: no cascade of broken links
                continue
            hdr, body = parse(text, rel, sink)
            if main:
                n += 1
            if hdr is None:
                continue
            cid = hdr.get("id", "")
            if cid and cid in seen:
                findings.append("%s: duplicate id %s (also %s)" % (rel, cid, seen[cid]))
            seen.setdefault(cid, rel)
            sup[cid] = hdr.get("superseded_by", "")
            if main:
                parsed.append((rel, hdr, body))
    rel_of = {h.get("id", ""): set(csv(h.get("related", ""))) for _, h, _ in parsed}
    for rel, hdr, body in parsed:
        check_card(rel, hdr, body, (mids, index, set(seen)), findings)
        for r in csv(hdr.get("related", "")):  # reciprocal: A lists B => B lists A (a missing card is the broken-link finding, not this one)
            if r in rel_of and hdr.get("id", "") not in rel_of[r]:
                findings.append("%s: related %s is one-way: card %s does not list %s back" % (rel, r, r, hdr.get("id", "")))
        if dump:
            cs, ts, dts = card_refs(hdr, body, mids)
            DUMP.append("CARD\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s" % (hdr.get("id", ""), ",".join(cs), ",".join(ts), hdr.get("superseded_by", ""),
                        hdr.get("cite", "").split(".")[0],
                        ",".join("%s:%d" % kv for kv in sorted(decision_cites(body).items())),
                        ",".join("%s=%s" % (h, "+".join(cs)) for h, cs in decision_bullets(body) if cs),
                        ",".join(dts)))
        x, steps = hdr.get("id", ""), 0
        while x and sup.get(x) and steps <= len(sup):
            x, steps = sup[x], steps + 1
            if x == hdr.get("id"):
                findings.append("%s: superseded_by is itself or forms a cycle" % rel)
                break
    if index is not None:
        ref_cite_checks(args[0], index, findings)
        doc_checks(index, parsed, set(seen), findings)
        bench_checks(index, parsed, set(seen), findings)
    if n == 0:
        refuse(findings, "%s: no cards" % args[0])
    elif parsed:
        library_own_checks(args[0], parsed, findings)
        near_copy_check(parsed, findings)
    return n


def ref_cite_checks(cards_dir, index, findings):
    """A `[cite: id]` in a sibling references/*.md (prod-architect/references next to prod-architect/cards) must be a row of the
    index: a reference file may not name a source nobody registered. No sibling references dir = nothing to check."""
    rdir = os.path.join(os.path.dirname(os.path.abspath(cards_dir)), "references")
    if not os.path.isdir(rdir):
        return
    index = dict(index)  # plus the reference-only sources: references/sources.tsv, same row shape, first column = id
    try:
        with open(os.path.join(rdir, "sources.tsv"), encoding="utf-8") as f:
            for l in f.read().split("\n"):
                if l.strip() and not l.startswith("#"):
                    index.setdefault(l.split("\t")[0].strip(), None)
    except FileNotFoundError:
        pass
    except (OSError, UnicodeDecodeError):
        findings.append("references/sources.tsv: unreadable")
    for name in sorted(os.listdir(rdir)):
        if not name.endswith(".md"):
            continue
        try:
            with open(os.path.join(rdir, name), encoding="utf-8") as f:
                text = f.read()
        except (OSError, UnicodeDecodeError):
            findings.append("references/%s: unreadable" % name)
            continue
        for m in re.finditer(r"\[cite: ([^\]]+)\]", text):
            for c in (x.strip() for x in m.group(1).split(",")):
                if c not in index:
                    findings.append("references/%s: cite %s is not a row of the index" % (name, c))


def doc_checks(index, parsed, allids, findings):
    """doc: rows (vendor documentation) carry their own evidence: URL, date accessed, the exact section, the card(s) the figure is
    authoritative for and the figure itself. A doc is cited only by the cards its row names, and each of those must cite it."""
    cites = {hdr.get("id", ""): {c.split(".")[0] for c in BULLET_CITE_RE.findall(body)} | {hdr.get("cite", "").split(".")[0]}
             for _, hdr, body in parsed}
    for did, row in sorted(index.items()):
        if not did.startswith("doc:"):
            continue
        add = lambda m: findings.append("index %s: %s" % (did, m))
        if not CITE_RE.match(did):
            add("malformed doc id (doc:[a-z0-9-]+)")
        if len(row) != len(DOC_COLS):
            add("doc row needs %d tab-separated columns (%s), has %d" % (len(DOC_COLS), ", ".join(DOC_COLS), len(row)))
            continue
        c = dict(zip(DOC_COLS, row))
        for k in DOC_COLS[1:]:
            if not c[k]:
                add("empty column %s" % k)
        if c["url"] and not DOC_URL_RE.match(c["url"]):
            add("url %r is not an https:// URL" % c["url"])
        if c["accessed"] and not DOC_DATE_RE.match(c["accessed"]):
            add("accessed %r is not a YYYY-MM-DD date" % c["accessed"])
        if c["section"] and len(c["section"]) < 4:
            add("section %r names no section" % c["section"])
        if c["figure"] and not re.search(r"\d", c["figure"]):
            add("figure %r holds no number" % c["figure"])
        wiring(did, c, cites, allids, add)


def wiring(did, c, cites, allids, add):
    """A doc or bench source is cited only by the cards its row names, and each of those must cite it."""
    auth = csv(c["authoritative_for"])
    for a in auth:
        if a in cites and did not in cites[a]:
            add("authoritative for card %s but that card does not cite it" % a)
        elif a not in allids:
            add("authoritative_for names unknown card %s" % a)
    for cid, cs in sorted(cites.items()):
        if did in cs and cid not in auth:
            add("cited by card %s, which its authoritative_for column does not list" % cid)


def bench_checks(index, parsed, allids, findings):
    """bench: rows cite a measurement this repository ran: a harness, the results file it wrote, the seed, the statistic and its
    figure.  The lint proves the wiring and that the results file still states `statistic = figure`; rerunning the harness is the
    measurement's own duty (its README states the tolerance)."""
    root = os.path.realpath(os.environ.get("CARD_LINT_ROOT") or os.path.dirname(HERE))
    cites = {hdr.get("id", ""): {c.split(".")[0] for c in BULLET_CITE_RE.findall(body)} | {hdr.get("cite", "").split(".")[0]}
             for _, hdr, body in parsed}
    for bid, row in sorted(index.items()):
        if not bid.startswith("bench:"):
            continue
        add = lambda m: findings.append("index %s: %s" % (bid, m))
        if not CITE_RE.match(bid):
            add("malformed bench id (bench:[a-z0-9-]+)")
        if len(row) != len(BENCH_COLS):
            add("bench row needs %d tab-separated columns (%s), has %d" % (len(BENCH_COLS), ", ".join(BENCH_COLS), len(row)))
            continue
        c = dict(zip(BENCH_COLS, row))
        for k in BENCH_COLS[1:]:
            if not c[k]:
                add("empty column %s" % k)
        for k in ("harness", "results"):
            v = c[k]
            if not v:
                continue
            if not BENCH_PATH_RE.match(v) or ".." in v.split("/"):
                add("%s %r is not a plain relative repo path" % (k, v))
            elif not os.path.isfile(os.path.join(root, v)) or not os.path.realpath(os.path.join(root, v)).startswith(root + os.sep):
                add("%s %s is not a file of the repository" % (k, v))
        if c["seed"] and not c["seed"].isdigit():
            add("seed %r is not an integer" % c["seed"])
        if c["figure"] and not re.search(r"\d", c["figure"]):
            add("figure %r holds no number" % c["figure"])
        if c["scope"] and len(c["scope"].split()) < 5:
            add("scope %r must say in 5+ words what does not transfer to production" % c["scope"])
        rp = os.path.join(root, c["results"]) if c["results"] and BENCH_PATH_RE.match(c["results"]) else ""
        if rp and os.path.isfile(rp) and c["statistic"] and c["figure"]:
            try:
                with open(rp, encoding="utf-8") as f:
                    lines = [l.strip() for l in f.read().split("\n")]
            except (OSError, UnicodeDecodeError):
                lines = []
            if "%s = %s" % (c["statistic"], c["figure"]) not in lines:
                add("results file %s does not state '%s = %s'" % (c["results"], c["statistic"], c["figure"]))
        wiring(bid, c, cites, allids, add)


def main(argv):
    findings = []
    try:
        n = run(argv, findings)
    except Exception as e:  # never a traceback
        refuse(findings, "internal error: %s: %s" % (type(e).__name__, e))
        n = 0
    for x in DUMP:
        print(x)
    for x in findings:
        print("FINDING " + x)
    if findings:
        print("card-lint: %d findings" % len(findings))
        return 2 if REFUSED else 1
    print("card-lint: %d ok" % n)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
