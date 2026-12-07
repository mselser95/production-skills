#!/usr/bin/env python3
"""selection-to-assemble.py -- turn a prod-architect selection.json into the argv of scripts/assemble.py.

Usage: python3 -I -B scripts/selection-to-assemble.py --selection FILE --dest DIR [--modules-dir DIR] [--cards-dir DIR]
       python3 -I -B scripts/selection-to-assemble.py --fields | --constraints

Prints the assemble.py argv, ONE ARGUMENT PER LINE (never a string to eval; a value holding a newline is refused).
Read it with `mapfile -t argv < <(...)` and run `"${argv[@]}"`. Exit 0 ok, 2 refused (the selection is wrong: fix it), 3 internal error (a tool bug: stop and report).

Rules (each one is mutation-tested in scripts/tests/selection-to-assemble-selftest.sh):
  schema    the file is validated by hand against _shared/formats/module-selection.schema.json (no jsonschema
            dependency); unknown keys, wrong types, duplicate JSON keys, a file over 256 KiB: refused.
  exist     every module id (selected and rejected) is a directory of prod-new/modules holding a module.json,
            looked up only AFTER the id passed the id grammar (so `../x`, `-x`, `a b` never reach the file system).
  cards     each module carries `cards` (>=1 ids) XOR `own` (reason, 20..200 chars); with --cards-dir every id must be a
            non-superseded <id>.md under it, without it a WARNING says ids were not checked.
  requires  a selected module whose `requires` is not also selected is REFUSED with the missing id named; the
            tool never adds a module on its own (the architect must justify each one with cards).
  conflicts two selected modules where one lists the other in `conflicts`: refused.
  rejected  a module both selected and rejected, or an id twice: refused.
  slots     SERVICE comes from `service` (only if a selected module declares it); EVERY other declared slot must
            be given in `slots` (a `literal` in module.json is the placeholder to replace, not a default: assemble.py
            requires every declared slot); value grammar == assemble.VALUE_RX; each module's max_len/charset applied;
            a slot no selected module declares: refused.
"""
import argparse, json, os, re, stat, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
MAX_BYTES = 256 * 1024

ID_RE = r"^[a-z][a-z0-9-]{0,39}$"
CARD_RE = r"^[a-z0-9][a-z0-9._-]{0,63}$"
ADR_RE = r"^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$"
SLOTNAME_RE = r"^[A-Z][A-Z0-9_]{0,31}$"
SLOTVAL_RE = r"^[A-Za-z0-9](?:[A-Za-z0-9._-]{0,62}[A-Za-z0-9_-])?$"  # == assemble.VALUE_RX, 1..MAX_VALUE(64); the selftest greps both
LINE_RE = r"^[^\n\r]+$"

# field path -> (kind, constraint). The selftest compares this table with the schema file.
FIELDS = {
    "schema_version": ("const", 1),
    "service": ("pattern", ID_RE),
    "layout": ("enum", ["single", "monorepo"]),
    "adr": ("pattern", ADR_RE),
    "slots": ("object", None),
    "slots.*": ("pattern", SLOTVAL_RE),
    "modules": ("array", (1, 32)),
    "modules[].id": ("pattern", ID_RE),
    "modules[].reason": ("line", (1, 200)),
    "modules[].cards": ("array", (1, 16)),
    "modules[].own": ("line", (20, 200)),
    "modules[].cards[]": ("pattern", CARD_RE),
    "rejected": ("array", (0, 32)),
    "rejected[].id": ("pattern", ID_RE),
    "rejected[].reason": ("line", (1, 200)),
}


LOWER = "abcdefghijklmnopqrstuvwxyz"
DIGITS = "0123456789"


def charset_ok(cs, v):   # copy of assemble.charset_ok; the selftest runs both over the same table
    if cs == "lower":
        return v != "" and all(c in LOWER for c in v)
    if cs == "lower-digits-dash":
        return v != "" and all(p != "" and all(c in LOWER + DIGITS for c in p) for p in v.split("-"))
    return v != "" and v[0] in LOWER + "_" and all(c in LOWER + DIGITS + "_" for c in v)


class Refused(Exception):
    pass


def refuse(msg):
    raise Refused(msg)


def _pairs(pairs):
    d = {}
    for k, v in pairs:
        if k in d:
            refuse("duplicate JSON key %r" % k)
        d[k] = v
    return d


def _bad_const(c):
    refuse("non-finite number %s" % c)


def is_str(v):
    return isinstance(v, str)


def need_pattern(path, v, pat):
    if not is_str(v) or not re.fullmatch(pat, v, re.ASCII):
        refuse("%s: must be a string matching %s" % (path, pat))


def need_line(path, v, lo, hi):
    if not is_str(v) or not (lo <= len(v) <= hi) or "\n" in v or "\r" in v:
        refuse("%s: must be one line of %d..%d characters" % (path, lo, hi))


def need_keys(path, obj, required, allowed):
    if not isinstance(obj, dict):
        refuse("%s: must be an object" % path)
    for k in required:
        if k not in obj:
            refuse("%s: missing required key %r" % (path, k))
    for k in obj:
        if k not in allowed:
            refuse("%s: unknown key %r" % (path, k))


def need_array(path, v, lo, hi):
    if not isinstance(v, list) or not (lo <= len(v) <= hi):
        refuse("%s: must be an array of %d..%d items" % (path, lo, hi))


def validate(sel):
    need_keys("selection", sel, ["schema_version", "service", "layout", "modules"],
              ["schema_version", "service", "layout", "adr", "slots", "modules", "rejected"])
    sv = sel["schema_version"]
    if isinstance(sv, bool) or not isinstance(sv, int) or sv != FIELDS["schema_version"][1]:
        refuse("schema_version: must be the integer 1")
    need_pattern("service", sel["service"], FIELDS["service"][1])
    if not is_str(sel["layout"]) or sel["layout"] not in FIELDS["layout"][1]:
        refuse("layout: must be one of %s" % FIELDS["layout"][1])
    if "adr" in sel:
        need_pattern("adr", sel["adr"], FIELDS["adr"][1])
    if "slots" in sel:
        sl = sel["slots"]
        if not isinstance(sl, dict) or len(sl) > 16:
            refuse("slots: must be an object of at most 16 entries")
        for k, v in sl.items():
            need_pattern("slots key", k, SLOTNAME_RE)
            need_pattern("slots.%s" % k, v, SLOTVAL_RE)
    mods = sel["modules"]
    need_array("modules", mods, *FIELDS["modules"][1])
    for i, m in enumerate(mods):
        p = "modules[%d]" % i
        need_keys(p, m, ["id", "reason"], ["id", "reason", "cards", "own"])
        if ("cards" in m) == ("own" in m):
            refuse("%s: give exactly one of `cards` (>= 1 decision-card ids) or `own` (a reason, no card exists)" % p)
        need_pattern(p + ".id", m["id"], ID_RE)
        need_line(p + ".reason", m["reason"], *FIELDS["modules[].reason"][1])
        if "own" in m:
            need_line(p + ".own", m["own"], *FIELDS["modules[].own"][1])
        else:
            need_array(p + ".cards", m["cards"], *FIELDS["modules[].cards"][1])
            for j, c in enumerate(m["cards"]):
                need_pattern("%s.cards[%d]" % (p, j), c, CARD_RE)
    if "rejected" in sel:
        rj = sel["rejected"]
        need_array("rejected", rj, *FIELDS["rejected"][1])
        for i, r in enumerate(rj):
            p = "rejected[%d]" % i
            need_keys(p, r, ["id", "reason"], ["id", "reason"])
            need_pattern(p + ".id", r["id"], ID_RE)
            need_line(p + ".reason", r["reason"], *FIELDS["rejected[].reason"][1])


CARD_MAX = 65536


def check_cards(sel, cards_dir):
    """Every card id must be a non-superseded REGULAR <id>.md file under cards_dir (id == file stem, as card-lint)."""
    found = {}
    for dp, dn, fn in os.walk(cards_dir):
        for f in fn:
            if f.endswith(".md") and f != "SCHEMA.md":
                found.setdefault(f[:-3], os.path.join(dp, f))
    for m in sel["modules"]:
        for c in m.get("cards", []):
            if c not in found:
                refuse("module %r cites card %r, which is not a file under %s" % (m["id"], c, cards_dir))
            path = found[c]
            try:
                if not stat.S_ISREG(os.lstat(path).st_mode):
                    refuse("card %r is not a regular file (symlink, fifo, directory or device): %s" % (c, path))
                fd = os.open(path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0))
                with os.fdopen(fd, "rb") as fh:
                    raw = fh.read(CARD_MAX + 1)
                if len(raw) > CARD_MAX:
                    refuse("card %r is over %d bytes" % (c, CARD_MAX))
                lines = raw.decode("utf-8").splitlines()
            except (OSError, UnicodeError) as e:
                refuse("card %r cannot be read: %s" % (c, e.__class__.__name__))
            hdr = ""
            for n, line in enumerate(lines):
                if n and line.strip() == "---":
                    break
                if line.startswith("superseded_by:"):
                    hdr = line.split(":", 1)[1].strip()
            if hdr:
                refuse("module %r cites card %r, superseded by %r: cite the successor" % (m["id"], c, hdr))


def load_manifest(modules_dir, mid):
    # mid already matched ID_RE: no separator, no leading dash, no dot.
    mj = os.path.join(modules_dir, mid, "module.json")
    if not os.path.isfile(mj):
        refuse("module %r does not exist (no %s)" % (mid, os.path.join("prod-new/modules", mid, "module.json")))
    with open(mj, "rb") as f:
        return json.loads(f.read().decode("utf-8"))


def plan(sel, modules_dir):
    ids = [m["id"] for m in sel["modules"]]
    rej = [r["id"] for r in sel.get("rejected", [])]
    for label, lst in (("modules", ids), ("rejected", rej)):
        seen = set()
        for i in lst:
            if i in seen:
                refuse("%s: id %r appears twice" % (label, i))
            seen.add(i)
    for i in ids:
        if i in rej:
            refuse("module %r is both selected and rejected" % i)
    man = {i: load_manifest(modules_dir, i) for i in ids + rej}
    for i in ids:
        for r in man[i].get("requires", []):
            if r not in ids:
                refuse("module %r requires %r, which is not selected (add it with its cards, or drop %r)" % (i, r, i))
        for c in man[i].get("conflicts", []):
            if c in ids:
                refuse("module %r conflicts with selected module %r" % (i, c))
    declared = {}   # slot name -> [(module id, max_len, charset)]; assemble requires EVERY declared slot
    for i in ids:
        for name, spec in (man[i].get("slots") or {}).items():
            spec = spec if isinstance(spec, dict) else {}
            declared.setdefault(name, []).append((i, spec.get("max_len"), spec.get("charset")))
    given = dict(sel.get("slots", {}))
    if "SERVICE" in given:
        refuse("slots: SERVICE is taken from `service`, do not give it")
    for name in given:
        if name not in declared:
            refuse("slot %r is declared by no selected module" % name)
    if "SERVICE" in declared:
        given["SERVICE"] = sel["service"]
    for name in declared:
        if name not in given:
            refuse("slot %r is declared by a selected module and not given in `slots`" % name)
        for mid, ml, cs in declared[name]:
            v = given[name]
            if ml is not None and len(v) > ml:
                refuse("module %r: slot %s value %r is longer than its max_len %d" % (mid, name, v, ml))
            if cs is not None and not charset_ok(cs, v):
                refuse("module %r: slot %s value %r is outside its charset %s" % (mid, name, v, cs))
    return ids, given


def read_selection(path):
    try:
        st = os.stat(path)
        if not os.path.isfile(path):
            refuse("selection %r is not a regular file" % path)
        if st.st_size > MAX_BYTES:
            refuse("selection file is %d bytes, over the %d limit" % (st.st_size, MAX_BYTES))
        with open(path, "rb") as f:
            raw = f.read(MAX_BYTES + 1)
    except OSError as e:
        refuse("cannot read selection: %s" % e)
    if len(raw) > MAX_BYTES:
        refuse("selection file is over the %d limit" % MAX_BYTES)
    try:
        return json.loads(raw.decode("utf-8"), object_pairs_hook=_pairs, parse_constant=_bad_const)
    except (ValueError, UnicodeDecodeError, RecursionError) as e:
        refuse("selection is not valid JSON: %s" % e)


def main(argv):
    ap = argparse.ArgumentParser(allow_abbrev=False, description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--selection")
    ap.add_argument("--dest")
    ap.add_argument("--modules-dir", default=os.path.join(ROOT, "prod-new", "modules"))
    ap.add_argument("--cards-dir", default=None)
    ap.add_argument("--fields", action="store_true")
    ap.add_argument("--constraints", action="store_true")
    a = ap.parse_args(argv)
    if a.fields:
        print("\n".join(sorted(FIELDS)))
        return 0
    if a.constraints:
        print(json.dumps(FIELDS, sort_keys=True))
        return 0
    try:
        if not a.selection or not a.dest:
            refuse("--selection and --dest are required")
        if a.dest.startswith("-"):
            refuse("--dest must not start with `-`")
        sel = read_selection(a.selection)
        validate(sel)
        ids, slots = plan(sel, a.modules_dir)
        if a.cards_dir is not None:
            if not os.path.isdir(a.cards_dir):
                refuse("--cards-dir %s is missing or not a directory" % a.cards_dir)
            check_cards(sel, a.cards_dir)
        elif any("cards" in m for m in sel["modules"]):
            print("selection-to-assemble: WARNING: card ids were not checked (pass --cards-dir prod-architect/cards)", file=sys.stderr)
    except Refused as e:
        print("selection-to-assemble: refused: %s" % e, file=sys.stderr)
        return 2
    except Exception as e:  # noqa: BLE001 -- never a traceback: an unexpected failure is a refusal
        print("selection-to-assemble: internal error: %s" % e.__class__.__name__, file=sys.stderr)
        return 3
    out = ["python3", "-I", "-B", os.path.join(HERE, "assemble.py"), "--dest", a.dest, "--layout", sel["layout"]]
    for i in ids:
        out += ["--module", i]
    for k in sorted(slots):
        out += ["--slot", "%s=%s" % (k, slots[k])]
    if a.modules_dir != os.path.join(ROOT, "prod-new", "modules"):
        out += ["--modules-dir", a.modules_dir]
    if any("\n" in x or "\r" in x for x in out):
        print("selection-to-assemble: refused: an argument holds a newline", file=sys.stderr)
        return 2
    print("\n".join(out))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
