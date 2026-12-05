#!/usr/bin/env python3
"""no_log gate: a task that carries a secret must say `no_log: true`; a variable file must not hold a literal secret.

A HEURISTIC over text (stdlib only, no YAML parser): it flags, a human decides.
A name is secret-like when one of its tokens (split on _ - and case) is pass / password / passwd / passphrase / pwd / pw /
token / secret / apikey / credential(s) / cred(s) / authorization / bearer, or two adjacent tokens are api+key, private+key,
secret+key, access+key (so ansible_become_pass, ansible_ssh_pass, X-Api-Key, db_password all match). A name whose LAST token is
lock / expire / file / path / length / algorithm / name / authentication / tries / dir is a setting ABOUT a secret.
Task files (*.yml and *.yaml under roles/*/tasks, roles/*/handlers, playbooks): a `- name:` block that has a secret-like key,
a secret-like identifier inside `{{ }}`, or a secret-like `loop_var` needs `no_log: true`.
Variable files (role defaults/vars, inventories, group_vars, host_vars; *.yml and *.yaml): a secret-like key must be empty, a
`{{ }}` expression that is not just a string literal, or `!vault`. A block scalar (| or >), a plain value and `{{ 'lit' }}`
are literals.
A secret-like key with a LITERAL value fails everywhere (task files, plays, flow mappings `{k: v}`, `environment:`), with
or without no_log: no_log hides a leak from logs, it does not make a committed secret acceptable. Secret words also match as
substrings of the name with separators removed (dbpassword, PGPASSWORD, MYSQL_PWD, AWS_SECRET_ACCESS_KEY).
Usage: infra_ansible_nolog.py <unit-dir>. Exit 1 with one line per finding.
"""
import pathlib
import re
import sys

SECRET_TOKENS = {
    "pass", "password", "passwd", "passphrase", "pwd", "pw", "token", "secret", "apikey",
    "credential", "credentials", "cred", "creds", "authorization", "bearer",
}
SECRET_SUBSTR = (
    "password", "passwd", "passphrase", "pwd", "secret", "token", "apikey", "privatekey", "credential", "authorization", "bearer",
)
SECRET_PAIRS = {("api", "key"), ("private", "key"), ("secret", "key"), ("access", "key")}
SAFE_LAST = {
    "lock", "expire", "file", "path", "length", "algorithm", "name", "authentication", "tries", "dir",
    "ttl", "days", "seconds", "enabled", "mode", "helper",
}

KEY = re.compile(r"^\s*-?\s*([A-Za-z0-9_.-]+)\s*:(?:\s+(.*))?$")
JINJA = re.compile(r"\{\{(.*?)\}\}")
IDENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
NO_LOG = re.compile(r"^\s*no_log\s*:\s*(true|yes)\s*$", re.I)
BLOCK_START = re.compile(r"^\s*-\s+name\s*:")
LOOP_VAR = re.compile(r"^\s*loop_var\s*:\s*(\S+)")


def secret_name(name: str) -> bool:
    spaced = re.sub(r"([a-z0-9])([A-Z])", r"\1_\2", name)
    toks = [t for t in re.split(r"[_\-.]+", spaced.lower()) if t]
    if not toks or toks[-1] in SAFE_LAST:
        return False
    if any(t in SECRET_TOKENS for t in toks):
        return True
    if any(w in "".join(toks) for w in SECRET_SUBSTR):
        return True
    return any(pair in SECRET_PAIRS for pair in zip(toks, toks[1:]))


FLOW = re.compile(r"\{([^{}]*:[^{}]*)\}")


BARE = re.compile(r"""^["']?(?:\d+|0[0-7]{3,4}|true|false|yes|no|null|~)["']?$""", re.I)
QUOTED = re.compile(r"""(['"])(?:\\.|(?!\1).)*\1""")
FILTER = re.compile(r"\|\s*[A-Za-z_]\w*")


def has_real_expression(val: str) -> bool:
    """True when a {{ }} in VAL still names a variable or calls a lookup after quoted strings and filter names are removed."""
    for expr in JINJA.findall(val):
        expr = FILTER.sub("", QUOTED.sub("", expr))
        if IDENT.search(expr):
            return True
    return False


DEFAULT_LIT = re.compile(r"""\|\s*(?:default|d)\s*\(\s*(['"])(?!\1)""")
TERNARY_LIT = re.compile(r"""(['"])[^'"]+\1\s+if\b|\belse\s+(['"])[^'"]""")


def embeds_literal(val: str) -> bool:
    """A quoted non-empty string used as a `default(...)` fallback or as a ternary branch is a committed literal."""
    return any(DEFAULT_LIT.search(e) or TERNARY_LIT.search(e) for e in JINJA.findall(val))


def is_literal(val: str) -> bool:
    """True when VAL is a committed literal: not empty, not !vault, not a bare int/bool/octal mode, and no {{ }}
    expression that reads a variable or a lookup. Text AROUND a real expression (`Bearer {{ token }}`) is a template, not
    a literal; `{{ 'x' | string }}` and `x{{ '' }}y` are literals dressed as expressions."""
    val = val.strip()
    if val in ("", '""', "''") or val.startswith("!vault") or BARE.match(val):
        return False
    if "{{" in val:
        return embeds_literal(val) or not has_real_expression(val)
    return True


def pairs(line: str):
    """(key, value) pairs of a line: the block-style `key: value` and every `{k: v, ...}` flow mapping."""
    m = KEY.match(line)
    if m:
        yield m.group(1), (m.group(2) or "")
    for seg in FLOW.findall(line):
        for item in seg.split(","):
            k, _, v = item.partition(":")
            if k.strip() and re.fullmatch(r"[A-Za-z0-9_.-]+", k.strip()):
                yield k.strip(), v


def jinja_secret(line: str) -> bool:
    return any(secret_name(i) for expr in JINJA.findall(line) for i in IDENT.findall(expr))


def yaml_files(unit: pathlib.Path, patterns):
    seen = set()
    for pat in patterns:
        for ext in ("yml", "yaml"):
            seen.update(unit.glob(f"{pat}.{ext}"))
    return sorted(seen)


def findings(unit: pathlib.Path):
    out = []
    for path in yaml_files(unit, ("roles/*/tasks/**/*", "roles/*/handlers/**/*", "playbooks/**/*")):
        blocks, cur = [], None
        for no, line in enumerate(path.read_text().splitlines(), 1):
            if BLOCK_START.match(line):
                cur = [no, []]
                blocks.append(cur)
            if cur is not None:
                cur[1].append(line)
        for start, lines in blocks:
            carries = False
            for line in lines:
                if line.lstrip().startswith("#"):
                    continue
                if any(secret_name(k) for k, _ in pairs(line)):
                    carries = True
                lv = LOOP_VAR.match(line)
                if lv and secret_name(lv.group(1)):
                    carries = True
                if jinja_secret(line):
                    carries = True
            if carries and not any(NO_LOG.match(ln) for ln in lines):
                out.append(f"{path.relative_to(unit)}:{start}: task carries a secret but has no `no_log: true`")
        for no, line in enumerate(path.read_text().splitlines(), 1):
            if line.lstrip().startswith("#"):
                continue
            for key, val in pairs(line):
                if secret_name(key) and is_literal(val):
                    out.append(f"{path.relative_to(unit)}:{no}: `{key}` holds a literal value; use a vault file or a lookup")
    var_files = yaml_files(
        unit,
        ("roles/*/defaults/**/*", "roles/*/vars/**/*", "inventories/**/*", "**/group_vars/**/*", "**/host_vars/**/*"),
    )
    for path in var_files:
        if path.name.startswith("vault"):
            continue
        for no, line in enumerate(path.read_text().splitlines(), 1):
            if line.lstrip().startswith("#"):
                continue
            for key, val in pairs(line):
                if secret_name(key) and is_literal(val):
                    out.append(f"{path.relative_to(unit)}:{no}: `{key}` holds a literal value; use a vault file or a lookup")
    return sorted(set(out))


if __name__ == "__main__":
    found = findings(pathlib.Path(sys.argv[1]))
    for f in found:
        print(f)
    sys.exit(1 if found else 0)
