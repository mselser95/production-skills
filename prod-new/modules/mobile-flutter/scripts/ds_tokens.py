"""Resolves the design system's token source (prod-new/modules/design-system/packages/tokens/src/json/*.json) into the values the Flutter
module vendors in lib/tokens/tokens.dart. Pure functions, no I/O except reading the four JSON files. Used by the module check (compare) and by
`mobile_flutter_check.py --emit-tokens` (generate). The design system is read, never edited."""
import json
import os
import re

FILES = ("primitives", "color.semantic", "dimensions", "typography.composition")
ALIAS = re.compile(r"^\{([^{}]+)\}$")
REM_PX = 16.0  # 1rem = 16 logical pixels (the web default); Flutter's unit is the logical pixel


def _walk(node, prefix, out):
    for key, child in node.items():
        if key.startswith("$") or not isinstance(child, dict):
            continue
        path = key if not prefix else prefix + "." + key
        if "$value" in child:
            out[path] = child["$value"]
        else:
            _walk(child, path, out)


def load(ds_tokens_dir):
    """-> (shared, {mode: leaves}) with raw (unresolved) values keyed by dotted path."""
    shared, modes = {}, {}
    for name in FILES:
        with open(os.path.join(ds_tokens_dir, "src", "json", name + ".json"), encoding="utf-8") as f:
            doc = json.load(f)
        if name == "color.semantic":
            for mode in ("light", "dark"):
                leaves = {}
                _walk(doc[mode], "", leaves)
                modes[mode] = leaves
        else:
            _walk(doc, "", shared)
    return shared, modes


def resolve(value, table, stack=()):
    if isinstance(value, str):
        m = ALIAS.match(value)
        if m:
            path = m.group(1)
            if path in stack or path not in table:
                raise ValueError("dangling or cyclic alias {%s}" % path)
            return resolve(table[path], table, stack + (path,))
    return value


def argb(hexstr):
    h = hexstr.lstrip("#").lower()
    if len(h) == 6:
        return "0xFF" + h.upper()
    if len(h) == 8:  # CSS #rrggbbaa -> Flutter 0xAARRGGBB
        return "0x" + (h[6:8] + h[0:6]).upper()
    raise ValueError("colour %s" % hexstr)


def px(dim):
    m = re.fullmatch(r"(-?[0-9.]+)(rem|px)", dim)
    if not m:
        raise ValueError("dimension %s" % dim)
    n = float(m.group(1)) * (REM_PX if m.group(2) == "rem" else 1.0)
    return repr(n)


def ident(path_parts):
    parts = []
    for i, p in enumerate(path_parts):
        p = re.sub(r"[^0-9A-Za-z]", "", p)
        if p[:1].isdigit():
            p = "n" + p
        parts.append(p if i == 0 else p[:1].upper() + p[1:])
    return "".join(parts)


def tokens(ds_tokens_dir):
    """-> ordered list of (class_name, dart_type, dart_name, dart_expr, source_path). The canonical content of lib/tokens/tokens.dart."""
    shared, modes = load(ds_tokens_dir)
    out = []
    for mode, cls in (("light", "DsLightColors"), ("dark", "DsDarkColors")):
        table = {**shared, **modes[mode]}
        for path in sorted(modes[mode]):
            if not path.startswith("color."):
                continue
            out.append((cls, "Color", ident(path.split(".")[1:]), "Color(%s)" % argb(resolve(table[path], table)), path))

    def group(cls, prefix, depth, kind):
        for path in sorted(p for p in shared if p.startswith(prefix + ".") and p.count(".") == depth):
            raw = resolve(shared[path], shared)
            name = ident(path.split(".")[1:] if depth == 1 else path.split(".")[1:])
            if kind == "px":
                out.append((cls, "double", name, px(raw), path))
            elif kind == "num":
                out.append((cls, "double", name, repr(float(raw)), path))
            elif kind == "weight":
                out.append((cls, "FontWeight", ident(path.split(".")[2:]), "FontWeight.w%d" % int(raw), path))
            elif kind == "ms":
                out.append((cls, "Duration", ident(path.split(".")[2:]), "Duration(milliseconds: %d)" % int(re.fullmatch(r"(\d+)ms", raw).group(1)), path))

    group("DsSpace", "space.inset", 2, "px")
    group("DsSpace", "space.stack", 2, "px")
    group("DsSpace", "space.inline", 2, "px")
    group("DsRadius", "radius", 1, "px")
    group("DsBorderWidth", "borderWidth", 1, "px")
    group("DsControlHeight", "controlHeight", 1, "px")
    group("DsFontSize", "fontSize", 1, "px")
    group("DsFontWeight", "font.weight", 2, "weight")
    group("DsLineHeight", "lineHeight", 1, "num")
    group("DsDuration", "motion.duration", 2, "ms")
    return out


def emit(ds_tokens_dir):
    toks = tokens(ds_tokens_dir)
    lines = [
        "// GENERATED from the design system's token source (design-system/packages/tokens/src/json/*.json) by",
        "// `python3 -I scripts/mobile_flutter_check.py --emit-tokens`. Do not edit: the module check resolves the same source and fails",
        "// when any value here differs, or a token is missing or extra. This is the ONE file where a raw colour or a number is written;",
        "// everything else in lib/ reads these names. A dimension is the design system's rem x 16 (logical pixels).",
        "// ignore_for_file: public_member_api_docs",
        "import 'package:flutter/painting.dart';",
        "",
    ]
    cur = None
    for cls, typ, name, expr, path in toks:
        if cls != cur:
            if cur is not None:
                lines += ["}", ""]
            lines.append("abstract final class %s {" % cls)
            cur = cls
        lines.append("  // %s" % path)
        lines.append("  static const %s %s = %s;" % (typ, name, expr))
    lines += ["}", ""]
    return "\n".join(lines)
