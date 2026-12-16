#!/usr/bin/env python3
"""skill-frontmatter-lint.py -- every <dir>/SKILL.md frontmatter against the Agent Skills specification.

Spec: https://agentskills.io/specification (source: github.com/agentskills/agentskills docs/specification.mdx).
Fields: name (required, 1-64, [a-z0-9-], no leading/trailing/double hyphen, equals the directory name), description
(required, 1-1024, non-empty), license, compatibility (1-500), metadata (map of string to string), allowed-tools (string).
Repo rules on top: `license` is required and must be LICENSE_VALUE, which is only valid while the repo LICENSE is the
all-rights-reserved proprietary text; `metadata.version` is required (dotted digits, a string).
Exit: 0 no findings - 1 findings - 2 cannot run. Usage: python3 -I scripts/skill-frontmatter-lint.py [--root DIR]
derived-from: the spec above (candidate, pinning: false, ttl: 2027-06-30)
"""
import os
import re
import sys

ALLOWED = {"name", "description", "license", "compatibility", "metadata", "allowed-tools"}
NAME_RE = re.compile(r"^[a-z0-9]+(-[a-z0-9]+)*$")  # no leading/trailing/consecutive hyphen
VERSION_RE = re.compile(r"^[0-9]+(\.[0-9]+)*$")
LICENSE_VALUE = "Proprietary. LICENSE at the repository root has complete terms"


def split_front(text):
    lines = text.split("\n")
    if not lines or lines[0].rstrip() != "---":
        return None, "no opening --- on line 1"
    for i in range(1, len(lines)):
        if lines[i].rstrip() == "---":
            return "\n".join(lines[1:i]), None
    return None, "no closing ---"


def lint_file(path, dirname, license_ok, yaml):
    out = []
    with open(path, encoding="utf-8") as fh:
        text = fh.read()
    front, err = split_front(text)
    if err:
        return [f"{path}: frontmatter: {err}"]
    keys = re.findall(r"^([^\s#:][^:]*):", front, re.M)
    for k in sorted({k for k in keys if keys.count(k) > 1}):
        out.append(f"{path}: duplicate top-level key '{k}'")
    try:
        fm = yaml.safe_load(front)
    except yaml.YAMLError as e:
        return out + [f"{path}: frontmatter is not valid YAML: {str(e).splitlines()[0]}"]
    if not isinstance(fm, dict):
        return out + [f"{path}: frontmatter is not a mapping"]
    for k in fm:
        if k not in ALLOWED:
            out.append(f"{path}: unknown top-level key '{k}' (allowed: {', '.join(sorted(ALLOWED))})")
    name = fm.get("name")
    if not isinstance(name, str) or not name:
        out.append(f"{path}: name is required (a non-empty string)")
    else:
        if len(name) > 64:
            out.append(f"{path}: name is {len(name)} chars (max 64)")
        if not NAME_RE.match(name):
            out.append(f"{path}: name '{name}' must be lowercase a-z0-9 and single hyphens, not starting or ending with one")
        if name != dirname:
            out.append(f"{path}: name '{name}' must equal the directory name '{dirname}'")
    desc = fm.get("description")
    if not isinstance(desc, str) or not desc.strip():
        out.append(f"{path}: description is required (a non-empty string)")
    elif len(desc) > 1024:
        out.append(f"{path}: description is {len(desc)} chars (max 1024)")
    comp = fm.get("compatibility")
    if "compatibility" in fm and (not isinstance(comp, str) or not 1 <= len(comp) <= 500):
        out.append(f"{path}: compatibility must be a string of 1-500 chars")
    if "allowed-tools" in fm and not isinstance(fm["allowed-tools"], str):
        out.append(f"{path}: allowed-tools must be a space-separated string")
    lic = fm.get("license")
    if lic is None:
        out.append(f"{path}: license is required")
    elif not license_ok:
        out.append(f"{path}: license cannot be checked: repo LICENSE is not the all-rights-reserved proprietary text")
    elif lic != LICENSE_VALUE:
        out.append(f"{path}: license must be '{LICENSE_VALUE}' (repo LICENSE is proprietary, all rights reserved)")
    md = fm.get("metadata")
    if not isinstance(md, dict):
        out.append(f"{path}: metadata is required: a map with a string version")
    else:
        for k, v in md.items():
            if not isinstance(k, str) or not isinstance(v, str):
                out.append(f"{path}: metadata.{k} must map a string key to a string value")
        ver = md.get("version")
        if not isinstance(ver, str) or not VERSION_RE.match(ver):
            out.append(f"{path}: metadata.version is required: a quoted dotted-number string such as \"1.0\"")
    return out


def main(argv):
    root = os.getcwd()
    if argv[:1] == ["--root"] and len(argv) == 2:
        root = argv[1]
    elif argv:
        print("usage: skill-frontmatter-lint.py [--root DIR]", file=sys.stderr)
        return 2
    try:
        import yaml
    except ImportError:
        print("skill-frontmatter-lint: PyYAML missing (pip install pyyaml)", file=sys.stderr)
        return 2
    try:
        with open(os.path.join(root, "LICENSE"), encoding="utf-8") as fh:
            lic = fh.read()
    except OSError as e:
        print(f"skill-frontmatter-lint: cannot read LICENSE: {e}", file=sys.stderr)
        return 2
    license_ok = "all rights reserved" in lic.lower() and "proprietary" in lic.lower()
    dirs = sorted(d for d in os.listdir(root)
                  if not d.startswith(".") and os.path.isfile(os.path.join(root, d, "SKILL.md")))
    if not dirs:
        print("skill-frontmatter-lint: no */SKILL.md under " + root, file=sys.stderr)
        return 2
    findings = []
    for d in dirs:
        findings += lint_file(os.path.join(root, d, "SKILL.md"), d, license_ok, yaml)
    for f in findings:
        print(f.replace(root + os.sep, "", 1))
    print(f"skill-frontmatter-lint: {len(dirs)} skills, {len(findings)} findings")
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
