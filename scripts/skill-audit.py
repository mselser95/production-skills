#!/usr/bin/env python3
"""skill-audit.py -- audit every skill dir and agent definition found IN THE TREE.

Usage: python3 -I -B scripts/skill-audit.py [--root DIR] [--ledger FILE] [--today YYYY-MM-DD] [--print-findings]
Exit 0 = "N ok" (every finding is ledgered, no ledger row stale/expired); 1 = findings; 2 = usage/crash.
Does NOT repeat skills-static.sh (frontmatter parses, name==dir, 400-char cap, dangling symlinks); it adds the
links / reachability / trigger / install-list / agent rules. A skill is any root subdir with SKILL.md or named prod-*.

Adopted from (read 2026-12-06):
 [1] Anthropic, "Skill authoring best practices" (platform.claude.com/docs/en/agents-and-tools/agent-skills/best-practices):
     name <=64 chars [a-z0-9-], no 'anthropic'/'claude'; description non-empty <=1024, says what AND when, no XML tags;
     SKILL.md body <500 lines; references ONE level deep, linked directly from SKILL.md; reference files >100 lines
     start with a table of contents; forward-slash paths.
 [2] Claude Code docs, sub-agents/skills frontmatter (code.claude.com/docs): agents need name, description, tools
     (allow-list) and a model alias (sonnet|opus|haiku|inherit); description is the routing text.
 [3] Repo rules: install.sh `skills=()` and the dirs on disk must agree; two skills sharing a trigger phrase make routing
     ambiguous (the model sees only descriptions).
Also: desc-no-exclusion (description needs a 'not for'/'not to'/'do not use' phrase or a ': prod-<other>' hand-off) and
stale-path (backticked `_shared/..`, `prod-*/..` or skill-relative `references/..` token must exist; placeholders, globs, $VARS,
URLs, lines saying 'generated/writes/created', and X.example.Y optional files are skipped; scripts/ benchmarks/ etc. are the
TARGET repo's layout too and are never checked).
Added by the B41 pass (each rule's source in its comment; the table is scripts/skill-audit.md):
 name-dir (name must equal the directory), name-hyphen (no leading/trailing hyphen, no '--'), desc-voice (third person),
 desc-time (no dated wording in a description), trigger-overlap (two skills claim near-identical triggers with no cross-
 reference). ADVISORY rules print 'WARN' lines and never change the exit code: trigger-overlap-warn, body-budget,
 body-time. A correct skill must never be rejected by a new rule: they were calibrated on the real tree first.
Accepted findings: benchmarks/skill-audit-ledger.tsv, columns path, rule, finding (the exact message), owner, reason,
expires. A row matches ONE finding, so a second finding of the same rule in the same file is still RED. Owner must be a real
owner, expiry <= today+90d, the header pins `# max-rows: N` (more rows FAIL; raising N is a visible diff); stale or expired
rows FAIL. Deliberately NOT rules: reference nesting through preamble.md (the repo's hub) and a TOC on long references.
"""
import datetime
import os
import re
import sys

MODELS = {"sonnet", "opus", "haiku", "inherit"}
DESC_MAX, BODY_MAX, MAX_DAYS = 1024, 500, 90
BAD_OWNERS = {"", "unassigned", "tbd", "none", "n/a", "na", "todo", "?"}
NEGATED_RE = re.compile(r"\b(do not|don't|never|not|no)\s+(trigger|invoke|use)\b[^.;]*", re.I)
WHEN_RE = re.compile(r"\b(use when|use this when|trigger when|invoke when|when the user|first step)\b", re.I)
# desc-no-exclusion: a routing exclusion is one of these phrasings (the ones the eleven real descriptions use), or a
# hand-off "<what>: prod-<other>" naming a different skill. A bare "never"/"only" is NOT enough.
EXCL_CLAUSE_RE = re.compile(r"(?:^|[.;(,]\s*)(?:not for|not meant for|do not use (?:when|for)|don't use (?:when|for)|not when)\s+([^.;)]+)", re.I)
EXCL_JUNK_RE = re.compile(r"^(?:the faint|anyone|everyone|everybody|people|those|you|us|me|kids|children|beginners?)\b", re.I)
SKILLSET = set()  # skill dir names of the audited tree, set in main()
# stale-path: a backticked token is a repo path only if its first segment is a top-level dir of the audited tree
# (derived, never hardcoded) or it is references/<file> relative to the skill. These never are repo paths:
BT_RE = re.compile(r"`([^`\n]+)`")
GEN_VERBS = r"(?:writes?|written|emits?|emitted|generates?|generated|creates?|created|produces?|produced|outputs?)"
GEN_BEFORE_RE = re.compile(r"\b" + GEN_VERBS + r"(?:\s+(?:to|into|as))?(?:\s+(?:the|a|an|new))?\s*$", re.I)
GEN_AFTER_RE = re.compile(r"[\s)]*(?:\(|\bis |\bare |\bgets )?\s*(?:generated|gitignored|git-ignored|created|written)\b", re.I)
NS_RE = re.compile(r"^(?:prod-[a-z0-9-]+|_[a-z0-9-]+)$")
# Only namespaces that are unambiguously THIS repo's are checked: top-level dirs named _* (_shared) or prod-* (a skill).
# scripts/ benchmarks/ registries/ verification/ ... are ALSO the layout of the TARGET repo a skill describes
# (scripts/verify-standard.sh, benchmarks/load/baseline.md), so a miss there is not evidence of staleness.
STATS = [0, 0]  # stale-path tokens [checked, skipped]
FINDINGS = []
WARNINGS = []
# desc-voice: first/second-person pronouns. Source [1] says to write the description in the third person, because it is
# injected into a system prompt and a point-of-view clash makes discovery worse. Quoted trigger phrases are what a USER
# says ("fix my build"), so they are blanked before the check, as are backticked tokens.
# Exempt quote forms (a quote never spans lines, so blanking is per line): straight "..." , curly “...” and ‘...’, single '...'
# (the opening ' must not follow a word character, so the apostrophe in "don't" opens nothing), and backticks of any run
# length (`x`, ``x``).
QUOTED_RE = re.compile(r'"[^"\n]*"|\u201c[^\u201d\n]*\u201d|\u2018[^\u2019\n]*\u2019|(?<!\w)\'[^\'\n]*\'(?!\w)|`+[^`\n]*`+')
# Second person and plural first person, any case, never inside a compound (you-know, we/they). 'us' is lowercase only
# (US-East is a region); bare 'I' only when it is a pronoun in practice: not before / or -, not after a numeral-like noun
# (Phase I, Type I), and followed by a lowercase word or a contraction ("I will", "I'm"). Still missed: a sentence-final "I".
VOICE_RE = re.compile(r"(?<![\w/-])(?:(?i:me|my|mine|myself|we|our|ours|ourselves|you|your|yours|yourself|yourselves)|us)(?![\w/-])")
VOICE_I_RE = re.compile(r"(?<![\w/-])I(?:'m|'ll|'ve|'d|(?=\s+[a-z]))(?![/-])")
VOICE_I_NOUN_RE = re.compile(r"\b(?:Phase|Type|Class|Tier|Level|Stage|Part|Group|Grade|Category|Annex|Appendix|Section|Step|Mode|Gen|Generation)\s+$")


def unquote(text):
    return "\n".join(QUOTED_RE.sub(" ", ln) for ln in text.split("\n"))


def voice_hit(desc):
    t = unquote(desc)
    m = VOICE_RE.search(t)
    if m:
        return m.group(0)
    for m in VOICE_I_RE.finditer(t):
        if not VOICE_I_NOUN_RE.search(t[:m.start()]):
            return m.group(0)
    return None


# desc-time / body-time: source [1] says not to put information that will become wrong (a date, "as of", "new in") in the
# skill text; a date in a description never stops being a routing claim. Body hits are advisory (a dated note can be legit).
# A bare year counts only with temporal context (in/since/as of/until/by/a month name before it, or -MM after it) and never
# as part of an identifier, unit or hyphenated compound (RFC 2119, port 2049, 2048-entry, ISO 8601 (from 1988)).
_YEAR = r"(?:19|20)\d{2}"
# a year-sized number followed by a quantity noun or unit is a count ("by 2048 buckets", "in 2000 rows", "until 2030 ms"), not a date.
# An explicit list rather than any plural word: "in 2025 skills changed" must stay RED. Missed: a count of a noun not listed.
_UNIT = r"(?:ms|us|ns|kb|mb|gb|tb|kib|mib|gib|bytes?|bits?|rows?|shards?|buckets?|entries|entry|items?|lines?|files?|nodes?|records?|requests?|users?|keys?|tokens?|chars?|threads?|workers?|slots?|pages?|blocks?|cores?|ports?|connections?|iterations?|seconds?|minutes?|hours?)"
_MONTH = r"(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\.?"
TIME_RE = re.compile(r"(?<![\w-])(?:as of|new in|newly|currently|recently|now supports|at the moment|for now)(?![\w-])"
                     r"|(?<![\w-])(?:(?:in|since|as of|until|by)|" + _MONTH + r")\s+" + _YEAR + r"(?!\w|-[A-Za-z]|\s+" + _UNIT + r"\b)"
                     r"|(?<![\w-])" + _YEAR + r"-(?:0[1-9]|1[0-2])(?![\w-])", re.I)
# body text cites papers by year ("(2014)") and says "currently" about the present design: only the dated-claim phrases count there
BODY_TIME_RE = re.compile(r"(?<![\w-])(?:as of (?:19|20)\d{2}|new in|newly (?:added|released)|recently|now supports|at the moment|for now)(?![\w-])", re.I)
BODY_WARN = 400  # body-budget: advisory at 80% of the 500-line cap in [1]; push long material to references/
# trigger-overlap: pairwise keyword overlap of the 'Use when' clauses (a deterministic stand-in for the should/should-not
# trigger tests of [1], which need a model). Overlap = shared / smaller set. Calibrated on the real tree: the closest real
# pair without a cross-reference sits at 0.22 (2 shared words); cross-referenced pairs reach 0.27.
OV_WARN, OV_WARN_N, OV_FAIL, OV_FAIL_N = 0.20, 2, 0.60, 4
STOP_WORDS = set("the a an and or of to for in on with when use used this that from into than then its their it is are be as at by not no only any each every one new once also but who which what how while where have has been being will can may should must does do done via per such other another".split())
GENERIC_WORDS = set("user users asks asked ask request wants needs need repo repos change changes task tasks prod service work skill".split())


def warn(path, rule, msg):
    if rule == "_off":
        return
    WARNINGS.append((path, rule, msg))


def add(path, rule, msg):
    if rule == "_off":
        return
    FINDINGS.append((path, rule, msg))


ERRS = []
CHECKED = [0]


def err(tag, msg):
    if tag != "_off":
        ERRS.append((tag, msg))


def frontmatter(text):
    lines = text.split("\n")
    if not lines or lines[0].strip() != "---":
        return None, text
    for i in range(1, len(lines)):
        if lines[i].strip() == "---":
            return parse_fm(lines[1:i]), "\n".join(lines[i + 1:])
    return None, text


def parse_fm(lines):
    out, i = {}, 0
    while i < len(lines):
        m = re.match(r"^([A-Za-z_][\w-]*):\s*(.*)$", lines[i])
        i += 1
        if not m:
            continue
        key, val = m.group(1), m.group(2).strip()
        if val in (">", "|", ">-", "|-", ">+", "|+"):
            buf = []
            while i < len(lines) and (lines[i].startswith((" ", "\t")) or not lines[i].strip()):
                buf.append(lines[i].strip())
                i += 1
            val = " ".join(b for b in buf if b)
        elif len(val) > 1 and val[0] == val[-1] and val[0] in "\"'":
            val = val[1:-1]
        out[key] = val
    return out


def read(p):
    try:
        with open(p, encoding="utf-8-sig", errors="replace") as f:
            return f.read()
    except OSError:
        return None


def discover(root):
    skills, nested = [], []
    for dp, dn, fn in os.walk(root):
        dn[:] = sorted(d for d in dn if not d.startswith(".") and d != "node_modules")
        rel = os.path.relpath(dp, root)
        depth = 0 if rel == "." else rel.count(os.sep) + 1
        if depth == 1 and (("SKILL.md" in fn) or os.path.basename(dp).startswith("prod-")):
            skills.append(rel)
        elif depth >= 2 and "SKILL.md" in fn:
            nested.append(rel)
        if depth >= 4:
            dn[:] = []
    return skills, nested


def trigger_phrases(desc):
    ph = set(m.strip().lower() for m in re.findall(r'"([^"]{6,})"', desc))
    for m in re.finditer(r"(?:trigger when|use when)\s*:?\s*(.*?)(?:do not trigger|\.\s|$)", desc, re.I):
        for part in re.split(r"[,;]|\bor\b", m.group(1)):
            part = part.strip().strip("\"'`").lower()
            if len(part.split()) >= 2:
                ph.add(part)
    return ph


def local_refs(text):
    refs = set()
    for m in re.finditer(r"\]\(([^)\s]+)\)", text):
        refs.add(m.group(1))
    for m in re.finditer(r"(?<![\w/.-])(references/[A-Za-z0-9_./-]+)", text):
        refs.add(m.group(1))
    out = []
    for r in refs:
        r = r.split("#")[0].rstrip(".,;:)`'\"")
        if not r or re.match(r"^[a-z]+:", r) or r.startswith(("/", "~")) or re.search(r"[*<>{}$]|\.\.\.", r):
            continue
        out.append(r)
    return sorted(out)


def _joined_lines(text):
    """Lines of text; a backticked token wrapped across a line break is re-joined ('/' or '-' wraps without a space)."""
    lines, out, i = text.split("\n"), [], 0
    while i < len(lines):
        ln = lines[i]
        while ln.count("`") % 2 == 1 and not ln.lstrip().startswith("```") and i + 1 < len(lines) and lines[i + 1].strip() \
                and not lines[i + 1].lstrip().startswith("```"):
            i += 1
            ln = ln + ("" if ln.endswith(("/", "-")) else " ") + lines[i].strip()
        out.append(ln)
        i += 1
    return out


def stale_paths(root, sd, rel_file, text, stats=None):
    """Yield each backticked repo-path token in text that does not exist. Counts checked/skipped tokens in stats."""
    for line in _joined_lines(text):
        for m in BT_RE.finditer(line):
            # only the token that is the direct object of a generating verb is skipped, never the whole line
            if GEN_BEFORE_RE.search(line[:m.start()]) or GEN_AFTER_RE.match(line[m.end():]):
                if stats is not None and "/" in m.group(1):
                    stats[1] += 1
                continue
            for tok in m.group(1).split():
                tok = tok.strip("\"',;()").rstrip(".:")
                tok = re.sub(r"(:\d+(-\d+)?|#.*)$", "", tok)
                if "/" not in tok or tok.endswith("/") or re.search(r"[<>*$…{}\[\]|=~]|://|\.\.\.|^[/.-]|//", tok):
                    continue
                first = tok.split("/")[0]
                if first == "references":
                    base = sd
                elif NS_RE.match(first):  # any prod-*/_* namespace is this repo's, even if its dir was renamed or deleted
                    base = root
                else:
                    if stats is not None:
                        stats[1] += 1
                    continue
                if stats is not None:
                    stats[0] += 1
                full = os.path.join(base, tok)
                stem, ext = os.path.splitext(full)
                # an org-specific optional file ships only as X.example.Y (gitignored copy target): not stale
                if not os.path.exists(full) and not os.path.exists(stem + ".example" + ext):
                    yield tok


def _stem(w):
    for suf in ("ing", "ed", "es", "s"):
        if w.endswith(suf) and len(w) - len(suf) >= 4:
            w = w[:-len(suf)]
            break
    return w[:-1] if w.endswith("e") and len(w) > 4 else w  # candidates/candidate, generating/generate meet


def trigger_keywords(desc):
    """Normalised content words of the 'Use when ...' clause (cue to the first exclusion clause), stemmed crudely."""
    m = WHEN_RE.search(desc)
    if not m:
        return set()
    t = re.split(r"(?:^|[.;(,]\s*)(?:not for|not meant for|do not use|don't use|not when)\b", desc[m.start():], flags=re.I)[0]
    return {_stem(w) for w in re.findall(r"[a-z][a-z0-9]{2,}", t.lower()) if w not in STOP_WORDS and w not in GENERIC_WORDS}


def audit_overlap(descs):
    """Pairwise trigger overlap. A pair that names the other skill in either description is disambiguated and quiet."""
    names = sorted(descs)
    kw = {n: trigger_keywords(descs[n]) for n in names}
    for i, a in enumerate(names):
        for b in names[i + 1:]:
            shared = kw[a] & kw[b]
            if not shared or not kw[a] or not kw[b]:
                continue
            ov = len(shared) / min(len(kw[a]), len(kw[b]))
            xref = any(re.search(r"(?<![\w-])" + re.escape(o) + r"(?![\w-])", descs[x]) for x, o in ((a, b), (b, a)))
            if xref:
                continue
            msg = "triggers overlap %.2f with %%s on %s, and neither description names the other" % (ov, ", ".join(sorted(shared)))
            if ov >= OV_FAIL and len(shared) >= OV_FAIL_N:
                add(a + "/SKILL.md", "trigger-overlap", msg % b)
                add(b + "/SKILL.md", "trigger-overlap", msg % a)
            elif ov >= OV_WARN and len(shared) >= OV_WARN_N:
                warn(a + "/SKILL.md", "trigger-overlap-warn", msg % b)
                warn(b + "/SKILL.md", "trigger-overlap-warn", msg % a)


def has_exclusion(desc, me):
    """True when desc routes away: it names an EXISTING OTHER skill as a hand-off, or has an explicit 'not for <noun phrase>' clause."""
    others = sorted(SKILLSET - {me}, key=len, reverse=True)
    handoff = bool(others) and bool(re.search(r"(?:[:\u2192(]|->|\buse|\binstead of)\s*(?:" + "|".join(map(re.escape, others)) + r")(?![\w-])", desc, re.I))
    clause = any(len(m.group(1).split()) >= 2 and not EXCL_JUNK_RE.match(m.group(1).strip()) for m in EXCL_CLAUSE_RE.finditer(desc))
    return handoff or clause


def audit_skill(root, s, corpus):
    sd = os.path.join(root, s)
    md = os.path.join(sd, "SKILL.md")
    text = read(md)
    CHECKED[0] += 1
    if text is None:
        add(s, "skill-md-missing", "no readable SKILL.md")
        return {}
    fm, body = frontmatter(text)
    p = s + "/SKILL.md"
    fm = fm or {}
    desc = fm.get("description", "")
    name = fm.get("name", "")
    if not desc:
        add(p, "desc-missing", "description missing or empty")
    else:
        if len(desc) > DESC_MAX:
            add(p, "desc-len", "description %d chars > %d" % (len(desc), DESC_MAX))
        if not WHEN_RE.search(NEGATED_RE.sub(" ", desc)):
            add(p, "desc-when", "description never says WHEN to use it (no 'Use when'/'TRIGGER when'/'first step' cue)")
        if not has_exclusion(desc, name or s):
            add(p, "desc-no-exclusion", "description never says when NOT to use it (no 'not for <noun phrase>' clause and no hand-off naming another existing skill)")
        if re.search(r"</?[a-z]+>", desc):
            add(p, "desc-xml", "description contains an XML tag")
    if name and (len(name) > 64 or not re.fullmatch(r"[a-z0-9-]+", name) or re.search("anthropic|claude", name)):
        add(p, "name-format", "name %r breaks [a-z0-9-]{1,64} / reserved words" % name)
    # [1] and the Agent Skills spec: the name is the directory name, and a hyphen is a separator, not an edge or a pair.
    if name and name != os.path.basename(s):
        add(p, "name-dir", "name %r != directory %r" % (name, os.path.basename(s)))
    if not name:
        add(p, "name-dir", "frontmatter has no name (the loader keys the skill on it)")
    if name and (name.startswith("-") or name.endswith("-") or "--" in name):
        add(p, "name-hyphen", "name %r has a leading/trailing hyphen or '--'" % name)
    if desc:
        if voice_hit(desc):
            add(p, "desc-voice", "description uses first/second person (%r); write it in the third person" % voice_hit(desc))
        if TIME_RE.search(unquote(desc)):
            add(p, "desc-time", "description has time-sensitive wording (%r)" % TIME_RE.search(unquote(desc)).group(0))
    nlines = len(body.split("\n"))
    if nlines > BODY_MAX:
        add(p, "body-lines", "body %d lines > %d" % (nlines, BODY_MAX))
    if BODY_WARN < nlines <= BODY_MAX:
        warn(p, "body-budget", "body %d lines, over the %d advisory line (hard cap %d): push long material to references/" % (nlines, BODY_WARN, BODY_MAX))
    tm = BODY_TIME_RE.search(unquote(body))
    if tm:
        warn(p, "body-time", "body has time-sensitive wording (%r)" % tm.group(0))
    for r in local_refs(re.sub(r"-\n\s*", "-", text)):  # a path wrapped after a hyphen
        if not os.path.exists(os.path.join(sd, r)):
            add(p, "link-missing", "points at %s which does not exist" % r)
    docs = [(p, text)]
    for dp, dn, fn in os.walk(os.path.join(sd, "references"), followlinks=True):
        dn.sort()
        for f in sorted(fn):
            if f.endswith(".md"):
                docs.append((s + "/" + os.path.relpath(os.path.join(dp, f), sd), read(os.path.join(dp, f)) or ""))
    for dp_, dt in docs:
        for tok in sorted(set(stale_paths(root, sd, dp_, dt, STATS))):
            add(dp_, "stale-path", "names %s which does not exist in the tree" % tok)
    # reachability of reference files
    rd = os.path.join(sd, "references")
    files = []
    for dp, dn, fn in os.walk(rd, followlinks=True):
        dn.sort()
        for f in sorted(fn):
            files.append(os.path.relpath(os.path.join(dp, f), sd))
    others = {}
    for dp, dn, fn in os.walk(sd, followlinks=True):
        for f in fn:
            fp = os.path.join(dp, f)
            rel = os.path.relpath(fp, sd)
            if rel.startswith("references/") and f.endswith((".md", ".sh", ".yaml", ".yml", ".py")):
                others[rel] = read(fp) or ""
    def mentions(t, rel):
        parts = rel.split("/")
        if rel in t or (len(parts) > 2 and ("references/" + parts[1] + "/") in t):
            return True
        return bool(re.search(r"(?<![\w-])" + re.escape(parts[-1]) + r"(?![\w-])", t))

    for rel in files:
        CHECKED[0] += 1
        if rel.count("/") > 2:
            add(s + "/" + rel, "ref-depth", "reference nested %d levels under the skill (one hop allowed)" % rel.count("/"))
    # reachable = walked from SKILL.md through references, or from an entry point (install.sh / agent naming THIS skill's path)
    reached = {r for r in files if mentions(text, r)}
    for rel in files:
        real = os.path.relpath(os.path.realpath(os.path.join(sd, rel)), os.path.realpath(root))
        if any(real in t or (s + "/" + rel) in t for t in corpus):
            reached.add(rel)
    todo = list(reached)
    while todo:
        cur = todo.pop()
        t = others.get(cur, "")
        for rel in files:
            if rel not in reached and rel != cur and mentions(t, rel):
                reached.add(rel)
                todo.append(rel)
    for rel in files:
        if rel not in reached:
            add(s + "/" + rel, "orphan-ref", "not reachable from SKILL.md (directly or through references) nor named by install.sh or an agent")
    return {"desc": desc}


def audit_agents(root):
    ad = os.path.join(root, "agents")
    if not os.path.isdir(ad):
        return
    for f in sorted(os.listdir(ad)):
        if not f.endswith(".md"):
            continue
        p = "agents/" + f
        CHECKED[0] += 1
        fm, _ = frontmatter(read(os.path.join(ad, f)) or "")
        if fm is None:
            add(p, "agent-field", "no frontmatter")
            continue
        for k in ("name", "description", "tools"):
            if not fm.get(k):
                add(p, "agent-field", "frontmatter lacks non-empty %s" % k)
        if fm.get("name") and fm["name"] != f[:-3]:
            add(p, "agent-field", "name %r != file stem %r" % (fm["name"], f[:-3]))
        if fm.get("model", "") not in MODELS:
            add(p, "agent-model", "model %r is not one of %s" % (fm.get("model"), sorted(MODELS)))


def audit_install(root, skills):
    t = read(os.path.join(root, "install.sh"))
    if t is None:
        add("install.sh", "install-missing", "no install.sh to compare the skill list with")
        return
    m = re.search(r"^skills=\(([^)]*)\)", t, re.M)
    if not m:
        add("install.sh", "install-missing", "no skills=(...) list found")
        return
    listed = set(m.group(1).split())
    for s in skills:
        if s not in listed:
            add(s, "install-missing", "skill dir not in install.sh skills=()")
    for s in sorted(listed - set(skills)):
        add(s, "install-extra", "in install.sh skills=() but no such skill dir")


def load_ledger(path, today):
    rows, pin = {}, None
    t = read(path) if path else None
    if t is None:
        err("ledger-max", "no ledger file at %s (an empty ledger still carries its '# max-rows: N' pin)" % path)
        return rows
    total = 0
    for n, line in enumerate(t.split("\n"), 1):
        m = re.match(r"#\s*max-rows:\s*(\d+)\s*$", line)
        if m:
            pin = int(m.group(1))
        if not line.strip() or line.startswith("#"):
            continue
        total += 1
        c = line.split("\t")
        if len(c) != 6 or not all(x.strip() for x in c):
            err("ledger-cols", "ledger line %d: need 6 non-empty tab columns (path, rule, finding, owner, reason, expires)" % n)
            continue
        if c[3].strip().lower() in BAD_OWNERS:
            err("ledger-owner", "ledger line %d: owner %r is not a real owner" % (n, c[3]))
        try:
            exp = datetime.date.fromisoformat(c[5].strip())
        except ValueError:
            err("ledger-date", "ledger line %d: expires %r is not YYYY-MM-DD" % (n, c[5]))
            continue
        if exp < today:
            err("ledger-expired", "ledger line %d: row %s %s expired %s" % (n, c[0], c[1], c[5]))
        if exp > today + datetime.timedelta(days=MAX_DAYS):
            err("ledger-horizon", "ledger line %d: expires %s is more than %d days away" % (n, c[5], MAX_DAYS))
        rows[(c[0].strip(), c[1].strip(), c[2].strip())] = n
    if pin is None:
        err("ledger-max", "ledger has no '# max-rows: N' header pin")
    elif total > pin:
        err("ledger-max", "ledger has %d rows, pinned maximum is %d (the ledger may only shrink)" % (total, pin))
    return rows


def main(argv):
    root, ledger, today, show = os.getcwd(), None, datetime.date.today(), False
    it = iter(argv)
    for a in it:
        if a == "--root":
            root = next(it)
        elif a == "--ledger":
            ledger = next(it)
        elif a == "--today":
            today = datetime.date.fromisoformat(next(it))
        elif a == "--print-findings":
            show = True
        else:
            print("usage: skill-audit.py [--root DIR] [--ledger FILE] [--today D] [--print-findings]", file=sys.stderr)
            return 2
    if ledger is None:
        ledger = os.path.join(root, "benchmarks", "skill-audit-ledger.tsv")
    skills, nested = discover(root)
    SKILLSET.clear()
    SKILLSET.update(os.path.basename(x) for x in skills)
    for n in nested:
        add(n + "/SKILL.md", "skill-nested", "SKILL.md below the top level is invisible to install.sh and the loader")
    corpus = [read(os.path.join(root, "install.sh")) or ""]
    adir = os.path.join(root, "agents")
    if os.path.isdir(adir):
        corpus += [read(os.path.join(adir, f)) or "" for f in sorted(os.listdir(adir)) if f.endswith(".md")]
    descs = {}
    for s in skills:
        descs[s] = audit_skill(root, s, corpus).get("desc", "")
    owners = {}
    for s, d in descs.items():
        for ph in trigger_phrases(d):
            owners.setdefault(ph, []).append(s)
    for ph, ss in sorted(owners.items()):
        if len(ss) > 1:
            for s in ss:
                add(s + "/SKILL.md", "trigger-dup", "trigger phrase %r is shared with %s" % (ph, ", ".join(x for x in ss if x != s)))
    audit_overlap(descs)
    audit_agents(root)
    audit_install(root, skills)
    if show:
        for p, r, m in sorted(set(FINDINGS)):
            print("%s\t%s\t%s" % (p, r, m))
        for p, r, m in sorted(set(WARNINGS)):
            print("%s\tWARN:%s\t%s" % (p, r, m))
        return 0
    rows = load_ledger(ledger, today)
    uniq = sorted(set(FINDINGS))
    keys = {(p, r, m) for p, r, m in uniq}
    bad = [(p, r, m) for p, r, m in uniq if (p, r, m) not in rows]
    for k, n in sorted(rows.items(), key=lambda kv: kv[1]):
        if k not in keys:
            err("ledger-stale", "ledger line %d: stale row %s %s matches no finding" % (n, k[0], k[1]))
    for p, r, m in sorted(set(WARNINGS)):
        print("WARN %s [%s] %s" % (p, r, m))
    for p, r, m in bad:
        print("FAIL %s [%s] %s" % (p, r, m))
    for tag, e in ERRS:
        print("FAIL [%s] %s" % (tag, e))
    if bad or ERRS:
        print("skill-audit: %d finding(s), %d ledger error(s) across %d skill(s)" % (len(bad), len(ERRS), len(skills)))
        return 1
    if not skills:
        print("skill-audit: FAIL no skills found under %s" % root)
        return 1
    print("skill-audit: %d skill(s) ok, %d file(s) audited (%d ledgered finding(s) accepted)" % (len(skills), CHECKED[0], len(rows)))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except Exception as e:  # a crash is never a pass
        print("skill-audit: crash %r" % (e,), file=sys.stderr)
        sys.exit(2)
