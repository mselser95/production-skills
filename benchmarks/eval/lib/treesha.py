"""treesha.py <dir>: stable content hash of a skill tree (12 hex chars).
Sorted relative paths + file bytes (symlinks followed, as the harness copies with cp -RL); .git/.hg/.svn skipped."""
import hashlib, os, sys

SKIP = {".git", ".hg", ".svn"}


def tree_sha(root):
    h = hashlib.sha256()
    for d, dirs, files in os.walk(root, followlinks=True):
        dirs[:] = sorted(x for x in dirs if x not in SKIP)
        for f in sorted(files):
            p = os.path.join(d, f)
            rel = os.path.relpath(p, root).replace(os.sep, "/")
            data = open(p, "rb").read()
            h.update(b"%d:%s\0%d:" % (len(rel.encode()), rel.encode(), len(data)))
            h.update(data)
    return h.hexdigest()[:12]


if __name__ == "__main__":
    print(tree_sha(sys.argv[1]))
