#!/usr/bin/env python3
"""extinstall.py <external-root> <dest-skills-dir>: install a third-party skill set as SKILLS ONLY (stdlib only)

The external text is untrusted. This installs, never executes, and is deliberately narrow:
  - only directories holding a SKILL.md are installed (searched in <root>/skills/*/ and <root>/*/);
  - only regular files with a text suffix (.md .txt .json .yaml .yml) are copied, mode 0644; symlinks are NOT followed, scripts
    (.sh .js .py ...), hooks/ and commands/ directories, .claude-plugin/ and dotdirs are DROPPED;
  - the copy is a fresh tree under <dest>; nothing in the source is run.
Prints one line `installed=<skills> files=<n> dropped=<n> dropped_dirs=<hooks,commands,...>` and exits 0; exit 2 when no skill was found.
"""
import os
import shutil
import sys

sys.dont_write_bytecode = True
TEXT = {".md", ".txt", ".json", ".yaml", ".yml"}
DROP_DIRS = {"hooks", "commands", ".claude-plugin", "scripts", "node_modules"}


def candidates(root):
    for base in (os.path.join(root, "skills"), root):
        if os.path.isdir(base):
            for n in sorted(os.listdir(base)):
                p = os.path.join(base, n)
                if not os.path.islink(p) and os.path.isfile(os.path.join(p, "SKILL.md")) and not os.path.islink(os.path.join(p, "SKILL.md")):
                    yield n, p


def install(root, dest):
    seen, files, dropped, ddirs = [], 0, 0, set()
    for name, src in candidates(root):
        if name in seen or name.startswith("."):
            continue
        seen.append(name)
        for d, dirs, fs in os.walk(src, followlinks=False):
            for x in list(dirs):
                if x in DROP_DIRS or x.startswith(".") or os.path.islink(os.path.join(d, x)):
                    ddirs.add(x)
                    dirs.remove(x)
            dirs.sort()
            for f in sorted(fs):
                p = os.path.join(d, f)
                if os.path.islink(p) or not os.path.isfile(p) or os.path.splitext(f)[1].lower() not in TEXT:
                    dropped += 1
                    continue
                rel = os.path.relpath(p, src)
                t = os.path.join(dest, name, rel)
                os.makedirs(os.path.dirname(t), exist_ok=True)
                shutil.copyfile(p, t)
                os.chmod(t, 0o644)
                files += 1
    return seen, files, dropped, sorted(ddirs)


if __name__ == "__main__":
    seen, files, dropped, ddirs = install(sys.argv[1], sys.argv[2])
    if not seen:
        print("extinstall: no SKILL.md directory under %s" % sys.argv[1], file=sys.stderr)
        sys.exit(2)
    print("installed=%d files=%d dropped=%d dropped_dirs=%s" % (len(seen), files, dropped, ",".join(ddirs) or "-"))
