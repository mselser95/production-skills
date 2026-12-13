#!/usr/bin/env python3
"""dependabot-schema-validate.py -- validate .github/dependabot.yml against the
VENDORED SchemaStore schema (scripts/dependabot-2.0.schema.json), offline.

  dependabot-schema-validate.py <schema.json> <dependabot.yml>

Why: an invalid key makes GitHub reject the whole file and Dependabot silently
stops updating (dependabot-coverage-fitness only reads coverage).

Honest scope. python3 stdlib only (no PyYAML, no jsonschema in the toolchain), so
two small subsets live here:
  * YAML: block mappings, block lists, `[a, b]` flow lists of scalars, quoted and
    plain scalars (int, true/false, null, string), comments. Anchors, aliases,
    block scalars (| >), flow mappings `{}`, tabs, multi-document and duplicate
    keys are REFUSED (exit 1), never guessed: an unread file is not a clean file.
  * JSON schema (draft-07): type, enum, const, properties, additionalProperties,
    required, items, min/maxItems, uniqueItems, min/maxLength, minimum, maximum,
    pattern, minProperties, allOf/anyOf/oneOf/not, if/then/else, local $ref.
    A keyword outside that list and outside the annotation list is REFUSED.
Exit 0 valid, 1 invalid or unreadable.
"""
import json
import re
import sys

ANNOT = {"$schema", "$id", "$comment", "title", "description", "default", "examples",
         "definitions", "x-intellij-enum-metadata", "x-intellij-html-description"}


class Bad(Exception):
    pass


# ----------------------------- YAML subset ---------------------------------
def scalar(s):
    s = s.strip()
    if s == "" or s in ("null", "~"):
        return None
    if s[0] in "&*|>{!%@`":
        raise Bad("unsupported YAML construct: %r" % s[:20])
    if s[0] in "\"'":
        q = s[0]
        if len(s) < 2 or s[-1] != q:
            raise Bad("unterminated or trailing text after quoted scalar: %r" % s[:30])
        body = s[1:-1]
        return body.replace("''", "'") if q == "'" else json.loads(s)
    if s[0] == "[":
        if s[-1] != "]":
            raise Bad("multi-line or malformed flow list: %r" % s[:30])
        inner = s[1:-1].strip()
        return [] if not inner else [scalar(p) for p in split_flow(inner)]
    if s in ("true", "false"):
        return s == "true"
    if re.fullmatch(r"-?\d+", s):
        return int(s)
    return s


def split_flow(s):
    parts, cur, q = [], "", None
    for ch in s:
        if q:
            cur += ch
            if ch == q:
                q = None
        elif ch in "\"'":
            q = ch
            cur += ch
        elif ch == ",":
            parts.append(cur)
            cur = ""
        else:
            cur += ch
    parts.append(cur)
    return parts


def strip_comment(line):
    q = None
    for i, ch in enumerate(line):
        if q:
            if ch == q:
                q = None
        elif ch in "\"'":
            q = ch
        elif ch == "#" and (i == 0 or line[i - 1] in " \t"):
            return line[:i]
    return line


def load_yaml(text):
    lines = []
    for raw in text.splitlines():
        if "\t" in raw[: len(raw) - len(raw.lstrip())]:
            raise Bad("tab indentation")
        s = strip_comment(raw).rstrip()
        if not s.strip():
            continue
        if s.strip() in ("---", "..."):
            if lines:
                raise Bad("multi-document YAML")
            continue
        lines.append([len(s) - len(s.lstrip(" ")), s.strip()])
    if not lines:
        raise Bad("empty file")
    val, i = block(lines, 0, lines[0][0])
    if i != len(lines):
        raise Bad("unparsed content at: %r" % lines[i][1][:40])
    return val


def block(lines, i, ind):
    if lines[i][1] == "-" or lines[i][1].startswith("- "):
        return blist(lines, i, ind)
    return bmap(lines, i, ind)


def blist(lines, i, ind):
    out = []
    while i < len(lines) and lines[i][0] == ind and (lines[i][1] == "-" or lines[i][1].startswith("- ")):
        rest = lines[i][1][1:]
        stripped = rest.lstrip(" ")
        if not stripped:
            i += 1
            if i < len(lines) and lines[i][0] > ind:
                v, i = block(lines, i, lines[i][0])
            else:
                v = None
            out.append(v)
            continue
        off = len(rest) - len(stripped) + 1
        if re.match(r"""[^\s"'\[{][^:]*:(\s|$)""", stripped) or re.match(r'''("[^"]*"|'[^']*'):(\s|$)''', stripped):
            lines[i] = [ind + off, stripped]
            v, i = bmap(lines, i, ind + off)
        else:
            v = scalar(stripped)
            i += 1
        out.append(v)
    return out, i


def bmap(lines, i, ind):
    out = {}
    while i < len(lines) and lines[i][0] == ind:
        t = lines[i][1]
        m = re.match(r"""("[^"]*"|'[^']*'|[^\s"'\[{\-][^:]*|-[^\s:][^:]*):(?:\s+(.*))?$""", t)
        if not m:
            raise Bad("cannot read line as `key: value`: %r" % t[:50])
        k = scalar(m.group(1))
        k = str(k) if not isinstance(k, str) else k
        if k in out:
            raise Bad("duplicate key %r" % k)
        v = m.group(2)
        i += 1
        if v is None or v.strip() == "":
            if i < len(lines) and (lines[i][0] > ind or (lines[i][0] == ind and (lines[i][1] == "-" or lines[i][1].startswith("- ")))):
                v, i = block(lines, i, lines[i][0])
            else:
                v = None
        else:
            v = scalar(v)
        out[k] = v
    if i < len(lines) and lines[i][0] > ind:
        raise Bad("unexpected indentation at: %r" % lines[i][1][:40])
    return out, i


# --------------------------- JSON schema subset -----------------------------
def tname(v):
    if v is None:
        return "null"
    if isinstance(v, bool):
        return "boolean"
    if isinstance(v, int):
        return "integer"
    if isinstance(v, float):
        return "number"
    if isinstance(v, str):
        return "string"
    return "array" if isinstance(v, list) else "object"


def type_ok(v, t):
    n = tname(v)
    return n == t or (t == "number" and n == "integer")


def resolve(root, ref):
    if not ref.startswith("#/"):
        raise Bad("non-local $ref %r" % ref)
    node = root
    for p in ref[2:].split("/"):
        node = node[p.replace("~1", "/").replace("~0", "~")]
    return node


def check(root, sch, v, path, errs):
    if sch is True or sch == {}:
        return
    if sch is False:
        errs.append("%s: not allowed" % path)
        return
    for kw in sch:
        if kw not in ANNOT and kw not in KW:
            raise Bad("schema keyword %r is not supported by this validator (%s)" % (kw, path))
    if "$ref" in sch:
        check(root, resolve(root, sch["$ref"]), v, path, errs)
    if "type" in sch:
        ts = sch["type"] if isinstance(sch["type"], list) else [sch["type"]]
        if not any(type_ok(v, t) for t in ts):
            errs.append("%s: want type %s, got %s (%r)" % (path, "/".join(ts), tname(v), v))
            return
    if "enum" in sch and v not in sch["enum"]:
        errs.append("%s: %r is not one of %s" % (path, v, sch["enum"]))
    if "const" in sch and v != sch["const"]:
        errs.append("%s: must be %r, got %r" % (path, sch["const"], v))
    if isinstance(v, str):
        if "minLength" in sch and len(v) < sch["minLength"]:
            errs.append("%s: shorter than %d" % (path, sch["minLength"]))
        if "maxLength" in sch and len(v) > sch["maxLength"]:
            errs.append("%s: longer than %d" % (path, sch["maxLength"]))
        if "pattern" in sch and not re.search(sch["pattern"], v):
            errs.append("%s: %r does not match %s" % (path, v, sch["pattern"]))
    if isinstance(v, (int, float)) and not isinstance(v, bool):
        if "minimum" in sch and v < sch["minimum"]:
            errs.append("%s: %r below minimum %r" % (path, v, sch["minimum"]))
        if "maximum" in sch and v > sch["maximum"]:
            errs.append("%s: %r above maximum %r" % (path, v, sch["maximum"]))
    if isinstance(v, list):
        if "minItems" in sch and len(v) < sch["minItems"]:
            errs.append("%s: fewer than %d items" % (path, sch["minItems"]))
        if "maxItems" in sch and len(v) > sch["maxItems"]:
            errs.append("%s: more than %d items" % (path, sch["maxItems"]))
        if sch.get("uniqueItems") and len({json.dumps(x, sort_keys=True) for x in v}) != len(v):
            errs.append("%s: items are not unique" % path)
        if "items" in sch:
            for n, x in enumerate(v):
                check(root, sch["items"], x, "%s[%d]" % (path, n), errs)
    if isinstance(v, dict):
        props = sch.get("properties", {})
        if "minProperties" in sch and len(v) < sch["minProperties"]:
            errs.append("%s: fewer than %d properties" % (path, sch["minProperties"]))
        for r in sch.get("required", []):
            if r not in v:
                errs.append("%s: missing required key %r" % (path, r))
        for k, x in v.items():
            if k in props:
                check(root, props[k], x, "%s.%s" % (path, k), errs)
            elif sch.get("additionalProperties") is False:
                errs.append("%s: unknown key %r" % (path, k))
            elif isinstance(sch.get("additionalProperties"), dict):
                check(root, sch["additionalProperties"], x, "%s.%s" % (path, k), errs)
    for s in sch.get("allOf", []):
        check(root, s, v, path, errs)
    if "anyOf" in sch:
        if not any(sub(root, s, v, path) for s in sch["anyOf"]):
            errs.append("%s: matches none of anyOf" % path)
    if "oneOf" in sch:
        n = sum(1 for s in sch["oneOf"] if sub(root, s, v, path))
        if n != 1:
            errs.append("%s: matches %d of oneOf, want exactly 1" % (path, n))
    if "not" in sch and sub(root, sch["not"], v, path):
        errs.append("%s: matches a forbidden `not` schema" % path)
    if "if" in sch:
        branch = "then" if sub(root, sch["if"], v, path) else "else"
        if branch in sch:
            check(root, sch[branch], v, path, errs)


KW = {"$ref", "type", "enum", "const", "properties", "additionalProperties", "required", "items",
      "minItems", "maxItems", "uniqueItems", "minLength", "maxLength", "minimum", "maximum",
      "pattern", "minProperties", "allOf", "anyOf", "oneOf", "not", "if", "then", "else"}


def sub(root, s, v, path):
    e = []
    check(root, s, v, path, e)
    return not e


def main(argv):
    if len(argv) != 3:
        print(__doc__.split("\n\n")[0], file=sys.stderr)
        return 1
    try:
        with open(argv[1], encoding="utf-8") as f:
            schema = json.load(f)
        with open(argv[2], encoding="utf-8") as f:
            doc = load_yaml(f.read())
        errs = []
        check(schema, schema, doc, "$", errs)
    except (Bad, OSError, ValueError, KeyError) as e:
        print("dependabot-schema-validate: %s: %s" % (argv[2], e), file=sys.stderr)
        return 1
    for e in errs:
        print("SCHEMA %s  %s" % (argv[2], e), file=sys.stderr)
    if errs:
        return 1
    print("dependabot-schema-validate: %s valid against the vendored dependabot-2.0 schema" % argv[2])
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
