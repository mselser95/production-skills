#!/usr/bin/env python3
"""variant.py -- the OPTIONAL prompt-paraphrase axis of a task (prompt sensitivity: Sclar et al. 2310.11324, Mizrahi et al. 2401.00595).

A task may carry <task>/prompt.variants/*.md: k paraphrases of task.json's `prompt` (same intent, same grader). The POOL of a task is
[base, *variants sorted by file name]; rep r runs pool[r mod len(pool)], so the same rep of the skill arm and the bare arm sees the same
wording (paired) and a rerun picks the same one (deterministic). Base is named "base", a variant by its file stem. A task without the
directory has a pool of one and the row carries NO prompt_variant field (existing rows and their consumers are unchanged).

  variant.py name <task_dir> <rep>    print the pool member's name for that rep ("" when the task has no variants)
  variant.py text <task_dir> <rep>    print its prompt text (the variant file's text, or task.json's prompt)

LINT (the rules live in lint.sh `validate`, which must stay self-contained: its selftest mutants copy lint.sh with two libs) refuses: anything in prompt.variants/ that is not a regular, non-empty *.md file (a grader or script there would be a second
grader: the grader is the task's grade.sh and nothing else); an empty directory; a variant equal to the base or to another variant
after whitespace/case normalisation (a whitespace-only diff is not a paraphrase); a length outside [LO, HI] x the base length (a much
shorter text drops the contract, a much longer one adds hints); a variant that names the skill (the arm leak lint already forbids in
the base). Files are read as UTF-8; text keeps its content, one trailing newline is dropped (the base is printed the same way).
"""
import json
import os
import sys


def load(task_dir):
    with open(os.path.join(task_dir, "task.json"), encoding="utf-8") as f:
        t = json.load(f)
    vdir = os.path.join(task_dir, "prompt.variants")
    names, texts = [], []
    if os.path.isdir(vdir):
        for fn in sorted(os.listdir(vdir)):
            p = os.path.join(vdir, fn)
            if fn.endswith(".md") and os.path.isfile(p) and not os.path.islink(p):
                with open(p, encoding="utf-8") as f:
                    s = f.read()
                names.append(fn[:-3])
                texts.append(s[:-1] if s.endswith("\n") else s)
    return t, vdir, names, texts


def pool(task_dir):
    t, vdir, names, texts = load(task_dir)
    if not names:
        return [], []
    return ["base"] + names, [t["prompt"]] + texts


def main(argv):
    if len(argv) < 3 or argv[1] not in ("name", "text"):
        print(__doc__.split("\n\n")[0], file=sys.stderr)
        return 2
    cmd, d = argv[1], argv[2]
    try:
        rep = int(argv[3])
        names, texts = pool(d)
        if not names:
            if cmd == "text":
                print(load(d)[0]["prompt"])
            return 0
        i = rep % len(names)
        print(names[i] if cmd == "name" else texts[i])
    except Exception as e:  # noqa: BLE001
        print("variant: %s" % e, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
