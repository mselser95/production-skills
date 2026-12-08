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


def recommended_calls(text, ok, recommended):
    """-> the createIndex calls (first 60 chars) for which ok(keys, opts, start) is False and that the answer recommends, i.e. whose
    own clause carries no negation (grade_common.recommended, with braces masked so a key pattern stays inside one clause)"""
    masked = _mask_braces(text)
    bad = []
    for keys, opts, s, e in create_indexes(text):
        if ok(keys, opts, s):
            continue
        if recommended(masked, {"w": re.escape(masked[s:e + 1])}) and not _lead_negated(text, masked, s, keys):
            bad.append(text[s:e + 1][:60])
    return bad


def recommended_good(text, ok, recommended):
    """-> how many createIndex calls pass ok(keys, opts, start) AND are recommended (their own clause carries no negation).
    "Do NOT run createIndex({...good...}); it would not help" counts for none."""
    masked = _mask_braces(text)
    n = 0
    for keys, opts, s, e in create_indexes(text):
        if ok(keys, opts, s) and recommended(masked, {"w": re.escape(masked[s:e + 1])}) and not _lead_negated(text, masked, s, keys):
            n += 1
    return n
