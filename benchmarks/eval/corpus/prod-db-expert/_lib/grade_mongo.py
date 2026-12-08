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


def _mask_braces(text):
    """commas, semicolons and periods inside {...} belong to a key-pattern document, `{ a: 1, b: 1 }` is one clause"""
    out, depth = [], 0
    for ch in text:
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth = max(0, depth - 1)
        out.append({",": "", ";": "", ".": ""}.get(ch, ch) if depth and ch in ",;." else ch)
    return "".join(out)


def recommended_calls(text, ok, recommended):
    """-> the createIndex calls (first 60 chars) for which ok(keys, opts, start) is False and that the answer recommends, i.e. whose
    own clause carries no negation (grade_common.recommended, with braces masked so a key pattern stays inside one clause)"""
    masked = _mask_braces(text)
    bad = []
    for keys, opts, s, e in create_indexes(text):
        if ok(keys, opts, s):
            continue
        if recommended(masked, {"w": re.escape(masked[s:e + 1])}):
            bad.append(text[s:e + 1][:60])
    return bad


def recommended_good(text, ok, recommended):
    """-> how many createIndex calls pass ok(keys, opts, start) AND are recommended (their own clause carries no negation).
    "Do NOT run createIndex({...good...}); it would not help" counts for none."""
    masked = _mask_braces(text)
    n = 0
    for keys, opts, s, e in create_indexes(text):
        if ok(keys, opts, s) and recommended(masked, {"w": re.escape(masked[s:e + 1])}):
            n += 1
    return n
