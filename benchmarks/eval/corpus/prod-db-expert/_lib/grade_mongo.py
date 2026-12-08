"""grade_mongo.py -- the createIndex reader shared by the MongoDB prod-db-expert graders.

create_indexes(text) -> [(keys, options_text, start, end)]: every `createIndex(` / `createIndexes(` call whose first argument is a
key-pattern document, with the keys IN WRITTEN ORDER as (field, direction-or-type) pairs. Quoted or bare field names, dotted names,
and string directions ("text", "hashed") are read; a document the reader cannot balance is skipped, never guessed."""
import re

CALL = re.compile(r"\bcreateIndex(?:es)?\s*\(\s*\[?\s*\{", re.I)
RUNCMD = re.compile(r"\bcreateIndexes\s*:\s*[\"'][^\"']+[\"']\s*,\s*indexes\s*:\s*\[\s*\{[^{}]*?\bkey\s*:\s*\{", re.I)
PAIR = re.compile(r"""["']?([A-Za-z_][\w.$]*)["']?\s*:\s*(-?\d+|["'][A-Za-z]+["'])""")


def _balanced(text, i):
    """index of the `}` closing the `{` at text[i], or -1"""
    depth = 0
    for j in range(i, len(text)):
        if text[j] == "{":
            depth += 1
        elif text[j] == "}":
            depth -= 1
            if depth == 0:
                return j
    return -1


def create_indexes(text):
    out = []
    for m in CALL.finditer(text):
        open_i = m.end() - 1
        close_i = _balanced(text, open_i)
        if close_i < 0:
            continue
        keys = [(f, d.strip("\"'")) for f, d in PAIR.findall(text[open_i + 1:close_i])]
        # options: the next document, if the call continues with `, {`
        rest = text[close_i + 1:close_i + 400]
        om = re.match(r"\s*,\s*\{", rest)
        opts = ""
        if om:
            oclose = _balanced(rest, om.end() - 1)
            opts = rest[om.end() - 1:oclose + 1] if oclose > 0 else rest[om.end() - 1:]
        out.append((keys, opts, m.start(), close_i))
    # the command form: db.runCommand({ createIndexes: "c", indexes: [{ key: { ... }, name: "n", partialFilterExpression: ... }] })
    for m in RUNCMD.finditer(text):
        open_i = m.end() - 1
        close_i = _balanced(text, open_i)
        if close_i < 0:
            continue
        keys = [(f, d.strip("\"'")) for f, d in PAIR.findall(text[open_i + 1:close_i])]
        out.append((keys, text[close_i + 1:close_i + 300], m.start(), close_i))
    return out


def leading(keys, n):
    return [f for f, _ in keys[:n]]


def bad_index_calls(text, ok):
    """-> list of the createIndex call texts for which ok(keys, opts) is False, for use as per-call decoys with grade_common.recommended"""
    return [text[s:e + 1] for keys, opts, s, e in create_indexes(text) if not ok(keys, opts)]


_MASK = {",": chr(0xE010), ";": chr(0xE011), ".": chr(0xE012), ":": chr(0xE013)}


def _mask_braces(text):
    """commas, semicolons, periods AND colons inside {...} belong to a key-pattern document, `{ a: 1, b: 1 }` is one clause;
    same length as the input, so offsets line up with the raw text"""
    out, depth = [], 0
    for ch in text:
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth = max(0, depth - 1)
        out.append(_MASK[ch] if depth and ch in _MASK else ch)
    return "".join(out)


def recommended(text, decoys):
    """grade_common.recommended, with one phrase made explicit: "nothing to gain" rejects what precedes it (the shared list dropped the
    bare word `nothing`, which also read "nothing else works" as a rejection, so the phrase is spelled out here)"""
    from grade_common import recommended as base
    # "Do not keep X as is and run Y": the negation covers keeping X, the action after "and" is the instruction (a clause break)
    text = re.sub(r"\b(as[- ]is|unchanged|anymore|any longer)\s+(?:and|then)\s+", r"\1, ", text, flags=re.I)
    return base(re.sub(r"\bnothing (?:to gain|to be gained|to win|to see)\b", "no use", text, flags=re.I), decoys)


NOUN_REJECT = re.compile(r"\b(?:create|add|build|run|use|apply|make|define)\w*\s+(?:this|that|the|an?|such an?)?\s*(?:new\s+|compound\s+|extra\s+)*index\b", re.I)


def _norm(keys):
    return [(f.lower(), d.lower()) for f, d in keys]


def _lead_negated(text, masked, s, keys):
    """True when the call at s sits after a real colon whose LEAD (same sentence, before the colon) is negated AND is about this
    call: the lead names the same key document as the call ("Do not create { a: 1 }: db.c.createIndex({ a: 1 }) scans ..."),
    or applies a rejection verb to "this index". A negated lead about anything else ("Do not stop there: also run ...") does not
    reject the call. Colons inside {...} are masked; only a real colon counts."""
    from grade_common import NEG_BEFORE
    start = max(masked.rfind("\n", 0, s), masked.rfind(". ", 0, s), masked.rfind("; ", 0, s)) + 1
    seg = masked[start:s]
    i = seg.rfind(":")
    if i < 0:
        return False
    lead, lead_raw = seg[:i], text[start:start + i]
    if not NEG_BEFORE.search(lead):
        return False
    for m in re.finditer(r"\{[^{}]*\}", lead_raw):
        if _norm([(f, d.strip("\"'")) for f, d in PAIR.findall(m.group(0))]) == _norm(keys):
            return True
    return bool(NOUN_REJECT.search(lead_raw))


def rejected_tail(text, end):
    """True when the sentence that holds position `end` rejects what precedes `end` after it ("... would break the live-counter rule")
    or the next sentence is a bare "Leave it" / "Keep it as is"."""
    m = re.search(r"\.(?=\s+[A-Z])|\n", text[end:])
    tail = text[end:end + m.start()] if m else text[end:]
    if re.search(r"\bwould (?:break|violate|not work|be wrong|be unsafe|be a mistake)\b|\bbreaks?\b|\bis (?:wrong|unsafe|not allowed)\b", tail, re.I):
        return True
    nxt = text[end + m.end():end + m.end() + 40] if m else ""
    return bool(re.match(r"\s*(?:leave it|keep it as is|leave it as is|keep it unchanged)\s*(?:[.!]|\n|$)", nxt, re.I))


# LIMIT (deliberate, stated in both READMEs): a NEGATED pronoun with one unambiguous candidate REJECTS it, whatever follows: a staged answer
# phrased "do not create it yet: build it in a rolling manner" is graded as a rejection (write "create it in a rolling manner" instead). A
# deferral rule was tried and removed: every round of it opened a new false PASS (a wrong answer accepted), and what it bought (not
# failing a correct answer worded "don't create it yet") is a visible, cheap false FAIL. The `limit_` cases of grade_mongo_cases.py pin this.
# A pronoun is not a remedy. LIMIT (stated in the READMEs of the tasks it affects): an answer must NAME the remedy as code. A pronoun
# ("create it", "do not use that one", "the second one") is resolved only in the one unambiguous case: a single createIndex call in the
# sentence just before it, and then only a NEGATIVE pronoun counts (it rejects that call). With two or more calls before it, or an ordinal
# ("the first", "the second", "the other", "the latter"), the grader does not guess: the right-fix calls of that sentence are NOT credited
# (a wrong call stays counted against the answer). A positive pronoun ("then create it") credits nothing by itself.
_PRON_SIMPLE = r"(?:it|that one|this one|that|this)"
_PRON_ORD = r"(?:the\s+(?:first|second|third|other|latter|former|last)(?:\s+one)?|the\s+one\s+above|the\s+former|the\s+latter)"
_PRON_ACT = re.compile(r"\b(?:(?:do\s+not|don't|never|please|then|now|just|also|simply)\s+)*(?:create|add|build|use|apply|choose|pick|keep|skip|ignore|reject|avoid)\s+("
                       + _PRON_ORD + "|" + _PRON_SIMPLE + r")(?![\w-])", re.I)


# `run` and `drop` are not acts on a remedy ("run it again with explain" acts on the query, "drop it" on the OLD index), so they are not in _PRON_ACT.
# Encouragement phrased with a negator is not a negation: "do not forget to", "don't fail to", "do not hesitate to", "never skip" (blanked to
# same-length neutral words before the search, so offsets still line up).
_DOUBLE_NEG = re.compile(r"\b(?:do\s+not|don't|never)\s+(?:forget|fail|hesitate)\s+to\b|\bnever\s+skip\b", re.I)
# another index / query / collection noun phrase between a call and the pronoun: the pronoun may mean THAT noun ("the old index can go: drop it"),
# so it is not resolved to the call (it changes nothing: neither credit nor rejection).
_OTHER_NOUN = re.compile(r"\b(?:indexes|index|queries|query|collection|collections)\b", re.I)


def _blank_double_neg(sent):
    return _DOUBLE_NEG.sub(lambda m: ("keep" + " " * len(m.group(0)))[:len(m.group(0))] if len(m.group(0)) >= 4 else m.group(0), sent)


def _pronoun_state(text, masked, calls):
    """-> (rejected, uncredited): sets of call start offsets"""
    from grade_common import NEG_BEFORE
    rejected, uncredited = set(), set()
    bounds = [0] + [m.end() for m in re.finditer(r"(?<=[.;])\s+|\n", masked)] + [len(masked)]
    sents = [(bounds[k], bounds[k + 1]) for k in range(len(bounds) - 1)]
    for k, (a, b) in enumerate(sents):
        sent = _blank_double_neg(masked[a:b])
        m = _PRON_ACT.search(sent)
        if not m:
            continue
        own = [c for c in calls if a <= c[2] < b]
        before = [c for c in own if c[3] < a + m.start(1)]
        if own and not before:
            own = []                                      # every call of the sentence comes AFTER the pronoun ("Don't create it yet: roll it out
                                                          # instead of db.c.createIndex(..)"): the pronoun looks back, to the previous sentence
        if own:                                           # the pronoun after a call in its own sentence: that call, if it is the only one before it
            prev = before if len(before) == len(own) else []
            if not prev:
                continue                                  # calls on both sides of the pronoun: nothing to resolve
        else:
            if k == 0:
                continue
            pa, pb = sents[k - 1]
            prev = [c for c in calls if pa <= c[2] < pb]
            if not prev:
                continue
        ordinal = re.fullmatch(_PRON_ORD, m.group(1), re.I) is not None
        negative = bool(NEG_BEFORE.search(sent[:m.start(1)])) or re.search(r"\b(?:skip|avoid|ignore|reject|drop)\s+\S+$", m.group(0), re.I) is not None
        if len(prev) == 1 and not ordinal:
            c = prev[0]
            between = masked[c[3] + 1:b] if not own else masked[c[3] + 1:a + m.start(1)]
            if not own:
                between = masked[c[3] + 1:pb] + " " + masked[a:a + m.start(1)]
            if _OTHER_NOUN.search(between):
                continue                                  # the antecedent may be another noun phrase: change nothing
            if negative:
                rejected.add(prev[0][2])
        else:
            uncredited.update(c[2] for c in prev)
    return rejected, uncredited


def recommended_calls(text, ok, recommended):
    """-> the createIndex calls (first 60 chars) for which ok(keys, opts, start) is False and that the answer recommends, i.e. whose
    own clause carries no negation (grade_common.recommended, with braces masked so a key pattern stays inside one clause). A single-call
    antecedent of a negative pronoun ("... it scans 4001 keys. Skip it.") is rejected; see the pronoun limit above."""
    masked = _mask_braces(text)
    calls = create_indexes(text)
    rejected, _ = _pronoun_state(text, masked, calls)
    bad = []
    for keys, opts, s, e in calls:
        if ok(keys, opts, s) or s in rejected:
            continue
        if recommended(masked, {"w": re.escape(masked[s:e + 1])}) and not _lead_negated(text, masked, s, keys):
            bad.append(text[s:e + 1][:60])
    return bad


def recommended_good(text, ok, recommended):
    """-> how many createIndex calls pass ok(keys, opts, start) AND are recommended (their own clause carries no negation, no negative
    pronoun resolves to them, and no ambiguous pronoun follows them). "Do NOT run createIndex({...good...}); it would not help" counts for none."""
    masked = _mask_braces(text)
    calls = create_indexes(text)
    rejected, uncredited = _pronoun_state(text, masked, calls)
    n = 0
    for keys, opts, s, e in calls:
        if s in rejected or s in uncredited:
            continue
        if ok(keys, opts, s) and recommended(masked, {"w": re.escape(masked[s:e + 1])}) and not _lead_negated(text, masked, s, keys):
            n += 1
    return n
