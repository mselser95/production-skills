#!/usr/bin/env python3
"""sabotage.py <skill-dir> <sabotage.md> <dest-dir>

Builds the SABOTAGED copy of a skill for the `sabotaged` arm, deterministically: dest/SKILL.md =
the skill's own frontmatter (the `---` block, byte for byte: name and description, so the host
still loads the skill and the run still asks to use it) + the committed sabotage text as the whole
body. Nothing else of the skill is copied (references/, scripts: dropped). The only difference
from the `skill` arm is therefore the skill's content. Exit 0 ok | 2 unusable input (nothing
written beyond an empty dest).
"""
import os
import sys

sys.dont_write_bytecode = True


def main(argv):
    if len(argv) != 3:
        print("usage: sabotage.py <skill-dir> <sabotage.md> <dest-dir>", file=sys.stderr)
        return 2
    skill_dir, sab, dest = argv
    try:
        with open(os.path.join(skill_dir, "SKILL.md"), encoding="utf-8") as f:
            lines = f.read().split("\n")
        with open(sab, encoding="utf-8") as f:
            body = f.read()
    except (OSError, UnicodeDecodeError) as e:
        print("sabotage: cannot read input (%s)" % e, file=sys.stderr)
        return 2
    if not body.strip():
        print("sabotage: empty sabotage text %s" % sab, file=sys.stderr)
        return 2
    if not lines or lines[0].strip() != "---":
        print("sabotage: SKILL.md has no frontmatter", file=sys.stderr)
        return 2
    end = next((i for i in range(1, len(lines)) if lines[i].strip() == "---"), None)
    if end is None:
        print("sabotage: SKILL.md frontmatter is not closed", file=sys.stderr)
        return 2
    os.makedirs(dest, exist_ok=True)
    with open(os.path.join(dest, "SKILL.md"), "w", encoding="utf-8") as f:
        f.write("\n".join(lines[:end + 1]) + "\n" + body)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
