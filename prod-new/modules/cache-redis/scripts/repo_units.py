"""repo_units.py -- the `units:` list of a repo.yaml, for the module checks' "this unit is registered" rule.

ONE source, copied byte-identical into every module that ships a check (a gate fails when the copies
differ: scripts/tests/repo-units-selftest.sh). Standard library only: PyYAML is not guaranteed in a generated repo.

A strict YAML SUBSET, refused loudly (RepoYamlError names the line and the construct) rather than guessed:
  - `units:` is a top-level key at column 0, exactly (a `sub-units:` or a nested `units:` is not it).
  - entries: block (`- id: x` then keys at the same column) or flow (`- { id: x, ... }`, or the whole
    value as `units: [ { ... }, ... ]`), flow collections may span several lines.
  - only the keys at the entry's OWN column count; deeper lines belong to a nested value and are not read.
  - quotes must match; a quoted scalar must end the value; a quote does not span lines.
  - refused: tab indentation, a second document (`---` / `...` after content), anchors (&a), aliases (*a),
    tags (!t), merge keys (<<), a block plain scalar holding `: ` (write a flow map), duplicate keys,
    a unit entry that is not a mapping, an unterminated flow collection, block scalars (| >), a scalar continued on a
    deeper line, `units:` as a map, a double-quote escape other than \\ and \" . A leading BOM is stripped.
Usage as a command: python3 -I -B repo_units.py FILE key=value ...  -> exit 0 registered, 1 not, 2 refused."""
import re
import sys


class RepoYamlError(Exception):
    pass


def _err(n, msg):
    raise RepoYamlError("repo.yaml line %d: %s" % (n, msg))


def _strip(line, n):
    """The line without its trailing comment; refuses an unterminated quote. A quote opens only at a token start."""
    out, i, q, prev = [], 0, None, " "
    while i < len(line):
        c = line[i]
        if q:
            out.append(c)
            if q == '"' and c == "\\" and i + 1 < len(line):
                out.append(line[i + 1]); i += 2; continue
            if c == q:
                if q == "'" and i + 1 < len(line) and line[i + 1] == "'":
                    out.append("'"); i += 2; continue
                q = None
            prev = c; i += 1; continue
        if c in "\"'" and (prev in " \t[{,") :
            q = c
        elif c == "#" and prev in " \t":
            break
        out.append(c); prev = c; i += 1
    if q:
        _err(n, "unterminated %s quote (quoted scalars must close on their own line)" % ("double" if q == '"' else "single"))
    return "".join(out).rstrip()


def _masked(s):
    return re.sub(r"\"(?:[^\"\\]|\\.)*\"|'(?:[^']|'')*'", '""', s)


def _refuse_special(s, n):
    m = _masked(s)
    t = re.search(r"(?:^|[\s\[{,])([&*!][^\s,\]}]*)", m)
    if t:
        kind = {"&": "anchor", "*": "alias", "!": "tag"}[t.group(1)[0]]
        _err(n, "%s `%s` is not supported (write the unit entry out in full)" % (kind, t.group(1)))
    if re.search(r"(?:^|[\s\[{,-])<<\s*:", m):
        _err(n, "merge key `<<` is not supported")


def _quoted(s, n):
    q = s[0]
    i, out = 1, []
    while i < len(s):
        c = s[i]
        if q == '"' and c == "\\" and i + 1 < len(s):
            if s[i + 1] not in '\\"':
                _err(n, "unsupported escape `\\%s` in a double-quoted scalar (only \\\\ and \\\" are read; write the value plainly)" % s[i + 1])
            out.append(s[i + 1]); i += 2; continue
        if c == q:
            if q == "'" and i + 1 < len(s) and s[i + 1] == "'":
                out.append("'"); i += 2; continue
            return "".join(out), i + 1
        out.append(c); i += 1
    _err(n, "unterminated quote")


def _flow(text, pos, n):
    """Parse one flow value of `text` from pos; returns (value, next pos). Scalars are str, maps dict, seqs list."""
    def ws(p):
        while p < len(text) and text[p] in " \t\n":
            p += 1
        return p
    p = ws(pos)
    if p >= len(text):
        _err(n, "unterminated flow collection")
    c = text[p]
    if c == "{":
        d, p = {}, ws(p + 1)
        while True:
            if p >= len(text): _err(n, "unterminated flow map")
            if text[p] == "}": return d, p + 1
            k, p = _flow_scalar(text, p, n, True)
            p = ws(p)
            if p < len(text) and text[p] == ":":
                v, p = _flow(text, p + 1, n)
            else:
                v = ""
            if not isinstance(k, str): _err(n, "a map key must be a scalar")
            if k in d: _err(n, "duplicate key `%s`" % k)
            d[k] = v
            p = ws(p)
            if p < len(text) and text[p] == ",": p = ws(p + 1)
            elif p < len(text) and text[p] == "}": continue
            elif p >= len(text): _err(n, "unterminated flow map")
            else: _err(n, "expected `,` or `}` in a flow map")
    if c == "[":
        l, p = [], ws(p + 1)
        while True:
            if p >= len(text): _err(n, "unterminated flow sequence")
            if text[p] == "]": return l, p + 1
            v, p = _flow(text, p, n)
            l.append(v)
            p = ws(p)
            if p < len(text) and text[p] == ",": p = ws(p + 1)
            elif p < len(text) and text[p] == "]": continue
            elif p >= len(text): _err(n, "unterminated flow sequence")
            else: _err(n, "expected `,` or `]` in a flow sequence")
    return _flow_scalar(text, p, n, False)


def _flow_scalar(text, p, n, is_key):
    while p < len(text) and text[p] in " \t\n":
        p += 1
    if p < len(text) and text[p] in "\"'":
        v, e = _quoted(text[p:], n)
        return v, p + e
    e = p
    while e < len(text) and text[e] not in ",}]\n" and not (text[e] == ":" and (e + 1 >= len(text) or text[e + 1] in " \t\n,}]")):
        e += 1
    return text[p:e].strip(), e


def _block_value(rest, cont, n):
    v = _block_value1(rest, cont, n)
    if isinstance(v, str) and cont:
        _err(n, "a scalar continues on a deeper line (`%s`); one line per scalar" % cont[0].strip()[:40])
    return v


def _block_value1(rest, cont, n):
    """The value after `key:` on a block line (rest, comment stripped), cont = the item's deeper lines for a flow value."""
    if rest == "":
        return None
    if rest[0] in "\"'":
        v, e = _quoted(rest, n)
        if rest[e:].strip():
            _err(n, "text after the closing quote")
        return v
    if rest[0] in "{[":
        text = rest + "\n" + "\n".join(cont)
        v, e = _flow(text, 0, n)
        if text[e:].strip():
            _err(n, "text after the flow collection")
        return v
    if rest[0] in "|>":
        _err(n, "block scalar `%s` is not supported (write the value on the key's line)" % rest[0])
    if re.search(r":(\s|$)", rest):
        _err(n, "a plain scalar holds `: ` (`%s`); write the entry as a flow map { k: v, ... } or one key per line" % rest)
    return rest


_KEY = re.compile(r"""^("(?:[^"\\]|\\.)*"|'(?:[^']|'')*'|[A-Za-z0-9_][A-Za-z0-9_.\-/]*)[ \t]*:(?:[ \t]+(.*))?$""")


def _entry_map(first, col, body, n0):
    """A block entry: first = (n, text) of the first key line (at column col); body = [(n, indent, text)] after it."""
    lines = [(n0, col, first)] + body
    d, i = {}, 0
    while i < len(lines):
        n, ind, txt = lines[i]
        if ind != col:
            _err(n, "indentation %d inside an entry whose keys are at column %d" % (ind, col))
        m = _KEY.match(txt)
        if not m:
            _err(n, "not a `key: value` line (`%s`)" % txt)
        k = m.group(1)
        if k[0] in "\"'":
            k = _quoted(k, n)[0]
        j = i + 1
        cont = []
        while j < len(lines) and lines[j][1] > col:
            cont.append(lines[j][2]); j += 1
        if k in d:
            _err(n, "duplicate key `%s`" % k)
        d[k] = _block_value((m.group(2) or "").strip(), cont, n)
        i = j
    return d


def parse(text):
    """The list of unit dicts of a repo.yaml (values str, or dict/list/None for a nested value). [] when no `units:`."""
    raw = text.lstrip("\ufeff").split("\n")
    rows, seen_content, ndoc = [], False, 0
    for n, line in enumerate(raw, 1):
        line = line.rstrip("\r")
        if not line.strip():
            continue
        lead = re.match(r"^[ \t]*", line).group(0)
        if "\t" in lead:
            _err(n, "tab in the indentation (YAML forbids it; use spaces)")
        if line.startswith("%") and not seen_content:
            continue
        if re.match(r"^(---|\.\.\.)(\s|$)", line):
            if seen_content or ndoc:
                _err(n, "a second document (`%s`): repo.yaml must be ONE document" % line[:3])
            ndoc += 1
            rest = _strip(line[3:], n).strip()
            if rest:
                seen_content = True
            continue
        s = _strip(line, n)
        if not s.strip():
            continue
        seen_content = True
        rows.append((n, len(lead), s.strip(), s))
    start = None
    for idx, (n, ind, t, s) in enumerate(rows):
        if ind == 0 and re.match(r"^units[ \t]*:(\s|$)", t):
            if start is not None:
                _err(n, "duplicate top-level key `units`")
            start = idx
    if start is None:
        return []
    n0, _, t0, _ = rows[start]
    inline = re.sub(r"^units[ \t]*:", "", t0).strip()
    body = []
    depth = _masked(inline).count("{") + _masked(inline).count("[") - _masked(inline).count("}") - _masked(inline).count("]")
    for n, ind, t, s in rows[start + 1:]:
        if depth <= 0 and ind == 0 and not t.startswith("-"):
            break
        m = _masked(t)
        depth += (m.count("{") + m.count("[") - m.count("}") - m.count("]")) if inline else 0
        body.append((n, ind, t))
    for n, ind, t in [(n0, 0, inline)] + body:
        _refuse_special(t, n)
    if inline:
        text = inline + "\n" + "\n".join(t for _, _, t in body)
        v, e = _flow(text, 0, n0)
        if text[e:].strip():
            _err(n0, "text after the flow collection")
        if not isinstance(v, list):
            _err(n0, "`units:` must be a list (`[ ... ]` or `- ` entries), not a %s" % ("map" if isinstance(v, dict) else "scalar"))
        return [_unit(x, n0) for x in v]
    if not body:
        return []
    base = body[0][1]
    units, i = [], 0
    while i < len(body):
        n, ind, t = body[i]
        if ind != base or not (t == "-" or t.startswith("- ")):
            _err(n, "expected a `- ` entry at column %d" % base)
        j = i + 1
        sub = []
        while j < len(body) and not (body[j][1] == base and (body[j][2] == "-" or body[j][2].startswith("- "))):
            if body[j][1] <= base:
                _err(body[j][0], "indentation %d is not part of the entry at column %d" % (body[j][1], base))
            sub.append(body[j]); j += 1
        after = t[1:]
        rest = after.lstrip()
        if rest == "":
            if not sub:
                _err(n, "empty unit entry")
            col = sub[0][1]
            d = _entry_map(sub[0][2], col, sub[1:], sub[0][0])
        else:
            col = ind + 1 + (len(after) - len(rest))
            if rest[0] in "{[":
                text = rest + "\n" + "\n".join(x[2] for x in sub)
                v, e = _flow(text, 0, n)
                if text[e:].strip():
                    _err(n, "text after the flow collection")
                d = v
            else:
                d = _entry_map(rest, col, sub, n)
        units.append(_unit(d, n))
        i = j
    return units


def _unit(x, n):
    if not isinstance(x, dict):
        _err(n, "a unit entry must be a mapping, not a %s" % ("list" if isinstance(x, list) else "scalar"))
    return x


def registered(text, want):
    """True when some unit carries every key/value of want (exact string match). Raises RepoYamlError on refusal."""
    return any(all(u.get(k) == v for k, v in want.items()) for u in parse(text))


def main(argv):
    if len(argv) < 3 or any("=" not in a for a in argv[2:]):
        sys.stderr.write("usage: repo_units.py FILE key=value ...\n")
        return 2
    want = dict(a.split("=", 1) for a in argv[2:])
    try:
        with open(argv[1]) as f:
            return 0 if registered(f.read(), want) else 1
    except RepoYamlError as e:
        sys.stderr.write("%s\n" % e)
        return 2
    except OSError as e:
        sys.stderr.write("repo_units: %s\n" % e)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
