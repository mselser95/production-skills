"""skill-sql-live.py -- the pure parts of skill-sql-live.sh (no I/O except reading the markdown and writing the work dir),
so a selftest can prove them without Docker.

  extract <references-dir> <work-dir>   write fence.NNN.sql / fence.NNN.tag (runnable) and skip.NNN (templates)
  classify                              read psql output on stdin (VERBOSITY=sqlstate); print `FAIL <states>`,
                                        `TOLERATED <states>` or `OK`; exit 1 only for FAIL

Rules (the header of skill-sql-live.sh states the same):
  * only a references file carrying `<!-- sql-parse -->` is read;
  * a fence with an angle-bracket placeholder (<t>, <pid>) is a template: skipped and listed;
  * positional parameters $1, $2, ... $10 are replaced BY TOKEN with NULL (so $10 is not NULL0), except in a fence
    naming GENERIC_PLAN, which needs the parameters and runs as written;
  * a fence that names pg_stat_statements is skipped, with that reason, when the server did not preload it (flag --no-pgss).
SQLSTATE verdicts: class 22 (data exception) and 23 (integrity violation) are TOLERATED (a NULL bound for a NOT NULL
column is not a text defect); every other state is a FAIL (42 syntax or name, 25001 CONCURRENTLY inside a transaction,
0A000, 55000 ...)."""
import os
import re
import sys

MARK = "<!-- sql-parse -->"
FENCE = re.compile(r"^```sql[ \t]*\n(.*?)^```[ \t]*$", re.S | re.M)
PLACEHOLDER = re.compile(r"<[a-z_ ]+>")
PARAM = re.compile(r"\$[0-9]+(?![0-9A-Za-z_])")
STATE = re.compile(r"^ERROR:\s+([0-9A-Z]{5})\b", re.M)
TOLERATED_CLASSES = ("22", "23")


def bind(fence):
    return fence if "GENERIC_PLAN" in fence else PARAM.sub("NULL", fence)


def extract(refs, work, pgss=True):
    n = 0
    for name in sorted(os.listdir(refs)):
        if not name.endswith(".md"):
            continue
        with open(os.path.join(refs, name), encoding="utf-8") as f:
            text = f.read()
        if MARK not in text:
            continue
        for i, body in enumerate(FENCE.findall(text), 1):
            tag = "%s#%d" % (name[:-3], i)
            reason = None
            if PLACEHOLDER.search(body):
                reason = "template with an angle-bracket placeholder"
            elif not pgss and "pg_stat_statements" in body:
                reason = "needs pg_stat_statements, which this server did not preload (the lane never alters a server)"
            if reason:
                with open(os.path.join(work, "skip.%03d" % n), "w") as f:
                    f.write("%s  (%s)" % (tag, reason))
            else:
                with open(os.path.join(work, "fence.%03d.tag" % n), "w") as f:
                    f.write(tag)
                with open(os.path.join(work, "fence.%03d.sql" % n), "w") as f:
                    f.write(bind(body))
            n += 1
    return n


def classify(output):
    states = STATE.findall(output)
    bad = [s for s in states if not s.startswith(TOLERATED_CLASSES)]
    if bad:
        return "FAIL", bad
    if states:
        return "TOLERATED", states
    return "OK", []


def main(argv):
    if len(argv) >= 4 and argv[1] == "extract":
        pgss = "--no-pgss" not in argv[4:]
        extract(argv[2], argv[3], pgss)
        return 0
    if len(argv) == 2 and argv[1] == "classify":
        verdict, states = classify(sys.stdin.read())
        print(verdict + (" " + " ".join(sorted(set(states))) if states else ""))
        return 1 if verdict == "FAIL" else 0
    print("usage: skill-sql-live.py extract <refs> <work> [--no-pgss] | classify", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
