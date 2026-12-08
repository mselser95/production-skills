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
NEG_AFTER = re.compile(r"^\W*(?:[\w'=%.()\-]+\W+){0,3}?(?:(?:is|are|would|will|does|do|did|can|could)\W+)?"
                       r"(?:not|never|cannot|can't|won't|wouldn't|doesn't|isn't|pointless|irrelevant|unhelpful|useless|unnecessary|"
                       r"unneeded|fails?|does not help|do not help)\b", re.I)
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


def create_statistics(text, columns, need_kind, forbid_kind=None):
    """True when some CREATE STATISTICS statement lists `need_kind` (and not `forbid_kind`) among its explicit kinds and names
    every column in `columns` after ON, in any order. A statement without an explicit kind list does not count."""
    for m in re.finditer(r"CREATE\s+STATISTICS\s+(?:IF\s+NOT\s+EXISTS\s+)?[\w.\"]+\s*\(([^)]*)\)\s*ON\s+([^;]*?)(?:\s+FROM\b|;|$)", text, re.I | re.S):
        kinds = {k.strip().lower() for k in m.group(1).split(",")}
        cols = {c.strip().lower() for c in m.group(2).split(",")}
        if need_kind in kinds and (forbid_kind is None or forbid_kind not in kinds) and all(c in cols for c in columns):
            return True
    return False
