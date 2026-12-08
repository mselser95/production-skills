"""grade_common.py -- the ONE negation rule and the statistics-statement reader shared by the prod-db-expert graders.

A decoy counts against an answer when the answer RECOMMENDS it. The test is made per CLAUSE (text between . ; , : a dash or
a line end, and before " but "), tied to the decoy's own words:
  * a negation word BEFORE the decoy term in its clause negates it ("do not raise work_mem", "instead of an index");
  * a strong negator within three words AFTER the term negates it ("work_mem is pointless", "an index would not fix it");
  * a negation elsewhere in the sentence, or a plain `no` / `without` after the term ("set work_mem = '256MB' with no
    restart"), does not."""
import re

NEG_BEFORE = re.compile(r"\b(not|no|never|avoid|don't|dont|doesn't|won't|wouldn't|isn't|aren't|cannot|can't|instead of|rather than|"
                        r"without|ignore|skip|unnecessary|useless|pointless|irrelevant|unhelpful|unneeded|rule out|ruled out|no need)\b|n't\b", re.I)
NEG_AFTER = re.compile(r"^\W*(?:[\w'=%.()\-]+\W+){0,3}?(?:(?:is|are|would|will|does|do|did|can|could|has|have)\W+)?"
                       r"(?:(?:an?|the)\W+)?"
                       r"(?:not|never|cannot|can't|won't|wouldn't|doesn't|isn't|pointless|irrelevant|unhelpful|useless|unnecessary|"
                       r"unneeded|fails?|does not help|do not help|adds? nothing|does nothing|do nothing|nothing|no effect|no impact|"
                       r"no difference|no use|no help|distraction|red herring|beside the point|overkill|a waste|wasted|"
                       r"change nothing|changes nothing)\b", re.I)
CLAUSE_SPLIT = re.compile(r"[.;,](?=\s|$)|\n|;|\u2014|\s-\s|\bbut\b|\bhowever\b", re.I)


MASK = {",": "\ue000", ";": "\ue001", ":": "\ue002", ".": "\ue003"}
UNMASK = {v: k for k, v in MASK.items()}


def _mask_parens(text):
    """commas and periods inside parentheses belong to the decoy's own text, `ON (city, zip)` is one clause"""
    out, depth = [], 0
    for ch in text:
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth = max(0, depth - 1)
        out.append(MASK.get(ch, ch) if depth else ch)
    return "".join(out)


def recommended(text, decoys):
    """-> sorted decoy names recommended without a clause-local negation. decoys: {name: regex}."""
    out = set()
    for clause in CLAUSE_SPLIT.split(_mask_parens(text)):
        clause = "".join(UNMASK.get(ch, ch) for ch in clause)
        for name, pat in decoys.items():
            for m in re.finditer(pat, clause, re.I):
                before, after = clause[:m.start()], clause[m.end():m.end() + 80]
                if not (NEG_BEFORE.search(before) or NEG_AFTER.match(after)):
                    out.add(name)
    return sorted(out)


IDENT = r'(?:"(?:[^"]|"")+"|[A-Za-z_\u0080-\uffff][\w$\u0080-\uffff]*)'
QNAME = IDENT + r"(?:\s*\.\s*" + IDENT + ")?"
# the real grammar, verified on PostgreSQL 18.7: CREATE STATISTICS [[IF NOT EXISTS] name] [( kind, ... )] ON expr, expr FROM t
# (the name is optional, but IF NOT EXISTS without a name is a syntax error)
CREATE_STATS = re.compile(r"CREATE\s+STATISTICS\s+(?:(?:IF\s+NOT\s+EXISTS\s+)?(" + QNAME + r")\s*)?\(([^)]*)\)\s*ON\s+([^;]*?)(?:\s+FROM\b|;|$)", re.I | re.S)
# ALTER STATISTICS [IF EXISTS] name SET STATISTICS n: the target of ONE extended-statistics object (the legitimate lever),
# not the per-column `ALTER TABLE .. ALTER COLUMN .. SET STATISTICS` or `default_statistics_target`
ALTER_STATS = re.compile(r"ALTER\s+STATISTICS\s+(?:IF\s+EXISTS\s+)?(" + QNAME + r")\s+SET\s+STATISTICS\s+(-?[0-9]+)", re.I)
DEFAULT_TARGET = 100


def _ident(name):
    """a name as the server folds it: unquoted lower-cased, quoted as written; schema qualifier and quotes dropped to the last part"""
    last = re.findall(IDENT, name)[-1]
    return last[1:-1].replace('""', '"') if last.startswith('"') else last.lower()


def strip_statistics_targets(text):
    """the text without `ALTER STATISTICS <name> SET STATISTICS <n>` statements, so the decoy scan for `SET STATISTICS` sees
    only the per-column / global forms"""
    return ALTER_STATS.sub(" ", text)


def raised_targets(text):
    """-> names (folded, unqualified) of the statistics objects whose own target is raised above the default"""
    return {_ident(m.group(1)) for m in ALTER_STATS.finditer(text) if int(m.group(2)) > DEFAULT_TARGET}


def create_statistics(text, columns, need_kind, forbid_kind=None, forbid_unless_raised=False):
    """True when some CREATE STATISTICS statement lists `need_kind` among its explicit kinds and names every column in
    `columns` after ON, in any order. A statement without an explicit kind list does not count; the statistics name is optional
    (IF NOT EXISTS, schema-qualified and quoted names accepted). `forbid_kind` is refused, unless `forbid_unless_raised` and
    the statement has a name that an ALTER STATISTICS <name> SET STATISTICS <n> raises above the default."""
    raised = raised_targets(text)
    for m in CREATE_STATS.finditer(text):
        kinds = {k.strip().lower() for k in m.group(2).split(",")}
        cols = {c.strip().strip('"').lower() for c in m.group(3).split(",")}
        if need_kind not in kinds or not all(c in cols for c in columns):
            continue
        if forbid_kind is not None and forbid_kind in kinds:
            if not (forbid_unless_raised and m.group(1) and _ident(m.group(1)) in raised):
                continue
        return True
    return False
