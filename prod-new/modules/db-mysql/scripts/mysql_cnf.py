"""mysql_cnf.py -- the ONE parser of a my.cnf-style option file for this module. mysql-check.sh (CONF rule, the allowlist) and
mysql_migration_lint.py (the server's lock_wait_timeout bound) both call it, so the two cannot read the same file two ways.

Standard library only. What it does, and refuses:
  entries(text)   -> (items, problems). items = [(section, raw_key, key, value, lineno)]: a line is a comment (`#`, `;`), a section header
                     `[name]` (lower-cased), or `key [= value]` (a bare key is the flag ON). key = raw key lower-cased with `-` read as `_`
                     (the server treats them alike). Values lose a trailing ` # comment` and surrounding quotes. problems: every `!include` /
                     `!includedir` line (the included file cannot be seen, so the checked file would not be the effective config), an option
                     before any section header.
  effective(items, groups) -> (opts, problems). Only the groups the server reads for this purpose are looked at (`groups`, lower-case names);
                     the `loose-` prefix is read as the option itself (the server honours it); the LAST assignment wins, as on the server, and
                     two assignments of one option with DIFFERENT values are a problem (refused: which one is meant is not for a lint to guess).
"""
import re

INCLUDE = "!"


def entries(text):
    items, problems, sec = [], [], None
    for no, ln in enumerate(text.splitlines(), 1):
        ln = ln.strip()
        if not ln or ln[0] in "#;":
            continue
        if ln.startswith(INCLUDE):
            problems.append("line %d: %s is refused (the included file cannot be seen, so the checked file would not be the effective config)" % (no, ln.split()[0]))
            continue
        m = re.match(r"^\[([^\]]*)\]$", ln)
        if m:
            sec = m.group(1).strip().lower()
            continue
        k, eq, v = ln.partition("=")
        raw = k.strip()
        v = re.sub(r"\s+#.*$", "", v).strip().strip("\"'") if eq else "ON"
        if sec is None:
            problems.append("line %d: option outside a group: %s" % (no, ln[:40]))
            continue
        items.append((sec, raw, raw.lower().replace("-", "_"), v, no))
    return items, problems


def effective(items, groups):
    opts, problems = {}, []
    for sec, raw, key, v, no in items:
        if sec not in groups:
            continue
        if key.startswith("loose_"):
            key = key[len("loose_"):]
        if key in opts and opts[key] != v:
            problems.append("line %d: %s is set to %r and to %r: refused, the lint does not guess which one the server ends with" % (no, key, opts[key], v))
        opts[key] = v
    return opts, problems
