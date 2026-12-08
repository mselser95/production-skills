"""grade_common.py -- the ONE negation rule and the statistics-statement reader shared by the prod-db-expert graders.

A decoy counts against an answer when the answer RECOMMENDS it. The test is made per CLAUSE (text between . ; , : a dash or
a line end, and before " but "), tied to the decoy's own words:
  * a negation word BEFORE the decoy term in its clause negates it ("do not raise work_mem", "instead of an index");
  * a strong negator within three words AFTER the term negates it ("work_mem is pointless", "an index would not fix it");
  * a lead-in that ENDS in a rule-out phrase ("Rule out the usual suspects: work_mem, an index on (a, b)") negates the list items, up
    to the end of the sentence (or of a bulleted list); "Avoid downtime: run VACUUM FULL" does not (see LEAD_END, IMPERATIVE);
  * a negation elsewhere in the sentence, or a plain `no` / `without` after the term ("set work_mem = '256MB' with no
    restart"), does not."""
import re

NEG_BEFORE = re.compile(r"\b(not|no|never|avoid|don't|dont|doesn't|won't|wouldn't|isn't|aren't|cannot|can't|instead of|rather than|"
                        r"without|ignore|skip|unnecessary|useless|pointless|irrelevant|unhelpful|unneeded|rule out|ruled out|no need)\b|n't\b", re.I)
NEG_AFTER = re.compile(r"^\W*(?:[\w'=%.()\-]+\W+){0,3}?(?:(?:is|are|would|will|does|do|did|can|could|has|have)\W+)?"
                       r"(?:(?:an?|the)\W+)?"
                       r"(?:not|never|cannot|can't|won't|wouldn't|doesn't|isn't|pointless|irrelevant|unhelpful|useless|unnecessary|"
                       r"unneeded|fails?|does not help|do not help|adds? nothing|does nothing|do nothing|no effect|no impact|"
                       r"no difference|no use|no help|distraction|red herring|beside the point|overkill|a waste|wasted|"
                       r"change nothing|changes nothing)\b", re.I)
CLAUSE_SPLIT = re.compile(r"([.;,](?=\s|$)|:(?=\s|$)|\n|;|\u2014|\s-\s|\bbut\b|\bhowever\b)", re.I)
# a clause that ENDS in one of these hands its negation to the clause after a colon: "an index is unnecessary: CREATE INDEX ..."
NEG_TAIL = re.compile(r"\b(?:not|never|unnecessary|useless|pointless|irrelevant|unhelpful|unneeded|a distraction|a red herring|no effect|"
                      r"not needed|not the fix|not the cause|a waste|wasted)\W*$|n't\W*$", re.I)
# A lead-in that RULES OUT what follows its colon ("Rule out the usual suspects: work_mem, an index ..."): the list items are negated.
# Deliberately NARROW (when in doubt the rule does NOT negate: a false fail is visible and cheap, a false pass defeats the grader):
#   * the rule-out phrase must be the LAST thing before the colon, at most followed by a generic noun ("the usual suspects",
#     "these", "options"): "Avoid downtime: run VACUUM FULL" and "To avoid a spill: raise work_mem" are recommendations, not lists;
#   * the text after the colon must not start with a recommending cue ("also", "then", ...) or an imperative verb or statement
#     keyword (IMPERATIVE: derived from what the graders' decoys start with: run, raise, set, create, drop, select, vacuum ...);
#   * only a decoy that BEGINS its clause is carried ("work_mem, random_page_cost"; "bump random_page_cost" is not an item).
# LIMITS: a ruled-out list is recognised after a colon (comma-separated, or bulleted with -, *, or 1. 2.) and after a clause that
# itself names a decoy ("Rule out work_mem, random_page_cost"); items written as sentences are not carried. A FIRST item that starts with an imperative
# verb or an SQL keyword ("Avoid these: VACUUM FULL") is not carried either: that is a false fail by design.
LEAD_END = re.compile(r"(?:\brule[sd]? out|\bruling out|\bavoid|\bsteer clear of)(?:\s+(?:the\s+)?(?:usual\s+)?"
                      r"(?:suspects?|these|those|candidates|options|levers))?\W*$", re.I)
LEAD_ANY = re.compile(r"\b(?:rule[sd]? out|ruling out|avoid|steer clear of)\b", re.I)
RECOMMEND_CUE = re.compile(r"\W*(?:also|then|and|plus|next|additionally|instead|but|now)\b", re.I)
IMPERATIVE = re.compile(r"\W*(?:please\s+)?(?:run|raise|set|add|create|use|increase|enable|lower|drop|do|select|alter|vacuum|reindex|"
                        r"analy[sz]e|call|execute|exec|grant|revoke|reassign|terminate|kill|cancel|change|tune|bump|turn|reduce|disable|"
                        r"truncate|delete|update|insert|copy|cluster|restart|reload|apply|try|consider|make|build|rebuild|define|"
                        r"issue|perform|start|stop|wrap|give|switch|put|move|rewrite|replace|remove|log|ignore|swallow|catch|"
                        r"retry|sleep|lock)\b", re.I)
# A ruled-out list that CONTRADICTS itself is not a rule-out: an item that asserts itself as the remedy ends the carry and is not
# negated ("Avoid: nothing, VACUUM FULL is the fix"), and so does a "which/that/this ..." clause that says so about the item before it
# ("Avoid the usual suspects: work_mem, VACUUM FULL, which is the fix here"); an item that means "nothing" ends the carry too, so
# what follows it is not negated ("Things to avoid: nothing, VACUUM FULL tonight"). The remedy phrases are the recommending
# vocabulary of RECOMMEND_CUE / IMPERATIVE in assertion form ("is the fix", "is required", "fixes", "I would", "you should").
# A remedy phrase that is negated or hedged (see plain_remedy) does not count. LIMITS: a contradiction spelled in another
# way ("VACUUM FULL, honestly the only option") is not seen and is negated like its list; a remedy two clauses after its item is not
# tied back to it.
REMEDY = re.compile(r"\b(?:is|are)\s+(?:also\s+|really\s+|actually\s+)?(?:the\s+)?(?:fix|answer|remedy|cure|solution|required|needed|necessary|"
                    r"recommended|what\s+(?:i|we)\s+would)\b|\b(?:fix(?:es)?|resolv(?:es?)|solv(?:es?)|cures?)\b|\bdo\s+this\b|"
                    r"\b(?:i|we)\s+(?:would|recommend|suggest|propose)\b|\byou\s+(?:should|must|need)\b|\bshould\s+be\s+(?:used|run|done|applied)\b", re.I)
# The remedy assertion must be PLAIN: unnegated and unhedged on BOTH sides of the remedy word, to the clause end. This rule only decides
# whether a NEGATED list item is un-negated; when the assertion is not plain ("fixes nothing here", "(often called the fix)", "is the fix
# only for SSD-less boxes"), the item stays negated: a false fail is cheap and visible, a false pass is the defect a grader exists to stop.
HEDGE_BEFORE = re.compile(r"\b(?:called|so-called|often|sometimes|usually|supposedly|allegedly|reportedly|apparently|said to|thought to|"
                          r"people (?:think|say|call)|some (?:say|think|call)|they (?:say|call)|might|may|could|if|when|where|whether)\b", re.I)
# ATTRIBUTION is a hedge too: reported speech by a THIRD party ("which people claim is the fix", "the docs say X fixes it", "it is often
# said to be the fix"). An attribution to the WRITER is not ("I think X is the fix", "I would say X fixes it", "we believe ...") and
# stays a plain remedy assertion: there is no third-party subject before the speech verb.
ATTRIBUTION = re.compile(r"\b(?:people|some|many|others|they|folks|users|everyone|anyone|critics|vendors|(?:the\s+)?(?:docs|manual|documentation|"
                         r"guides?|blogs?|tutorials?|forums?))\W+(?:\w+\W+){0,3}?(?:claims?|claimed|says?|said|thinks?|thought|believes?|believed|"
                         r"suggests?|suggested|assum(?:e|es|ed)|argu(?:e|es|ed)|told|calls?|called)\b|"
                         r"\bit\s+is\s+(?:\w+\s+)?(?:said|claimed|thought|believed|assumed|argued|suggested)\b|"
                         r"\b(?:said|claimed|thought|believed|assumed|argued|suggested|considered|regarded|deemed|seen|viewed)\s+(?:to\s+be|as)\b|"
                         r"\b(?:which|that|it)\s+(?:is|are|was|were)\s+(?:\w+ly\s+)?(?:said|claimed|thought|believed|assumed|argued|suggested|"
                         r"considered|regarded|deemed)\b", re.I)
NEG_WORDS_AFTER = re.compile(r"\b(?:not|never|no|nothing|none|neither|nor|hardly|barely|n't)\b|n't\b", re.I)
HEDGE_AFTER = re.compile(r"\b(?:only|except|unless|rarely|seldom|sometimes|often|usually|in other cases|in some cases|elsewhere|"
                         r"on other|for other|if|when|where)\b", re.I)


def plain_remedy(clause):
    """True when the clause asserts a remedy plainly: some REMEDY phrase with no negator or hedge before it, none after it up to the
    clause end (this clause only: a following clause like ', not here' is a clause of its own)"""
    for m in REMEDY.finditer(clause):
        before, after = clause[:m.start()], clause[m.end():]
        if NEG_BEFORE.search(before) or HEDGE_BEFORE.search(before) or ATTRIBUTION.search(before) or NEG_AFTER.match(after[:40]):
            continue
        if NEG_WORDS_AFTER.search(after) or HEDGE_AFTER.search(after):
            continue
        return True
    return False


# a clause that is ABOUT the item before it: a relative clause, or an assertive participle phrase ("..., confirmed to be the fix")
RELATIVE = re.compile(r"\W*(?:which|that|this|it|these|those|(?:\w+ly\s+)?(?:confirmed|proven|shown|known|verified|established|demonstrated|found)\s+to\s+be)\b", re.I)
NOTHING = re.compile(r"\W*(?:[-*\u2022]\s*)?(?:nothing|none|n/?a|no[- ]one|nobody|not applicable)\b", re.I)
BULLET = re.compile(r"\s*(?:[-*\u2022]\s)")
LEADING = re.compile(r"\W*(?:(?:an?|the|any)\s+)?$", re.I)     # nothing before the decoy but bullet marks and an article
NUMBERED = re.compile(r"(?m)^([ \t]*)\d{1,2}[.)][ \t]+")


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
    parts = CLAUSE_SPLIT.split(_mask_parens(NUMBERED.sub(r"\1- ", text)))   # clause, delimiter, clause, delimiter, ...
    carry = False
    carried = set()
    for idx in range(0, len(parts), 2):
        raw = parts[idx]
        clause = "".join(UNMASK.get(ch, ch) for ch in raw)
        colon = idx + 2 < len(parts) and parts[idx + 1] == ":"
        follow = "".join(UNMASK.get(ch, ch) for ch in parts[idx + 2]) if colon else ""
        hit = False
        remedy = plain_remedy(clause)
        if carry and remedy and RELATIVE.match(clause):
            out |= carried          # "..., VACUUM FULL, which is the fix here": the item before it was advice after all
        carried = set()
        for name, pat in decoys.items():
            for m in re.finditer(pat, clause, re.I):
                hit = True
                before, after = clause[:m.start()], (clause[m.end():] + (" " + follow if colon else ""))[:80]
                if NEG_BEFORE.search(before) or NEG_AFTER.match(after):
                    continue
                if carry and LEADING.match(before) and not remedy:
                    carried.add(name)
                else:
                    out.add(name)
        delim = parts[idx + 1] if idx + 1 < len(parts) else None
        nxt = "".join(UNMASK.get(ch, ch) for ch in parts[idx + 2]) if idx + 2 < len(parts) else ""
        if delim == ":":
            carry = bool(NEG_TAIL.search(clause)) or (bool(LEAD_END.search(clause)) and not RECOMMEND_CUE.match(nxt)
                                                      and not IMPERATIVE.match(nxt))
        elif delim == "," and not carry and hit and LEAD_ANY.search(clause) and not NEG_TAIL.search(clause):
            carry = not RECOMMEND_CUE.match(nxt) and not IMPERATIVE.match(nxt)   # "Rule out work_mem, random_page_cost"
        elif carry and (delim == "," or (delim == "\n" and BULLET.match(nxt))):
            carry = not NOTHING.match(clause)    # the list goes on, unless an item meant "nothing" (a remedy item is already not negated)
        else:
            carry = False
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


COLUMN_RAISE = re.compile(r"ALTER\s+TABLE\s+(?:IF\s+EXISTS\s+)?(?:ONLY\s+)?" + QNAME + r"\s+ALTER\s+(?:COLUMN\s+)?(" + IDENT + r")\s+SET\s+STATISTICS\s+(-?[0-9]+)", re.I)


def raised_columns(text):
    """-> column names (folded) whose PER-COLUMN target is raised above the default. Observed on PostgreSQL 18.7: an extended
    statistics object with no target of its own takes the larger of its columns' targets, so this also lets `mcv` hold the pairs"""
    return {_ident(m.group(1)) for m in COLUMN_RAISE.finditer(text) if int(m.group(2)) > DEFAULT_TARGET}


def column_raise_enables_mcv(text, columns, need_kind="dependencies", forbid_kind="mcv"):
    """True when the answer's only route for an `mcv` + `dependencies` statistics object over `columns` is a per-column raise of
    one of those columns (no ALTER STATISTICS on the object): then the raise is part of the fix, not the per-column decoy"""
    cols_raised = raised_columns(text)
    targets = raised_targets(text)
    for m in CREATE_STATS.finditer(text):
        kinds = {k.strip().lower() for k in m.group(2).split(",")}
        cols = {c.strip().strip('"').lower() for c in m.group(3).split(",")}
        if need_kind in kinds and forbid_kind in kinds and all(c in cols for c in columns) \
                and not (m.group(1) and _ident(m.group(1)) in targets) and any(c in cols_raised for c in columns):
            return True
    return False


def strip_column_raises(text):
    """the text without per-column `ALTER TABLE .. ALTER COLUMN .. SET STATISTICS n` statements"""
    return COLUMN_RAISE.sub(" ", text)


def create_statistics(text, columns, need_kind, forbid_kind=None, forbid_unless_raised=False):
    """True when some CREATE STATISTICS statement lists `need_kind` among its explicit kinds and names every column in
    `columns` after ON, in any order. A statement without an explicit kind list does not count; the statistics name is optional
    (IF NOT EXISTS, schema-qualified and quoted names accepted). `forbid_kind` is refused, unless `forbid_unless_raised` and
    the statement has a name that an ALTER STATISTICS <name> SET STATISTICS <n> raises above the default."""
    raised = raised_targets(text)
    col_raised = raised_columns(text)
    for m in CREATE_STATS.finditer(text):
        kinds = {k.strip().lower() for k in m.group(2).split(",")}
        cols = {c.strip().strip('"').lower() for c in m.group(3).split(",")}
        if need_kind not in kinds or not all(c in cols for c in columns):
            continue
        if forbid_kind is not None and forbid_kind in kinds:
            by_object = m.group(1) and _ident(m.group(1)) in raised
            by_column = any(c in col_raised for c in cols if c in columns)
            if not (forbid_unless_raised and (by_object or by_column)):
                continue
        return True
    return False
