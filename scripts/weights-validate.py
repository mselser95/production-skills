r"""weights-validate.py -- the ONE validation of benchmarks/selftest-weights.tsv (p380). Every reader of the file uses it
(selftest-weights-refresh.py, shard-model.py, time-budget-check.py, ci-durations.py, benchmarks/prepush-recall/evalsel.py). The shell readers (evidence-record.sh
--shard-plan, prepush-guard.sh, land-lock.sh, selftest-weights.sh, prepush-registry.sh) and the lone-copy fallbacks of shard-model.py / time-budget-check.py (a lone copy of a script runs in many selftests,
so it cannot depend on a sibling file) carry the SAME rule: the awk function `wrow` between the `weights-awk:begin|end` markers is byte-identical in the shell
scripts (prepush-registry.sh carries its own copy of the block, pinned too), and the Python fallbacks are this function's text; selftest-weights-refresh-selftest.sh pins both against this module with a battery.

THE RULE (one behaviour for every reader; a refusal is exit 2):
  - the file is split on `\n` ONLY (a last line without a newline is a line). Every line, comment and blank ones included, may hold only TAB and the printable
    ASCII bytes 0x20-0x7e: a CR (CRLF), NEL (U+0085), U+2028, any non-ASCII byte and any other control character is refused (an awk reader would otherwise
    disagree with Python's splitlines()).
  - a blank line (only spaces/tabs) and a line whose first non-blank character is `#` are skipped.
  - any other row is `suite<TAB>seconds`: exactly two fields, the suite non-empty, the seconds a plain decimal `[0-9]+(\.[0-9]+)?` (no sign, exponent, `1.`, `.5`,
    `1_000`, inf or nan), at least MIN_WEIGHT (a suite never costs 0 s; a weight under 1 would make the LPT packing treat it as free) and at most MAX_WEIGHT.
  - a file with no row at all (empty, or only comments and blanks) is refused: a table that weighs nothing is a missing table.

WHERE A BAD TABLE IS FATAL AND WHERE IT ONLY WARNS: a push's own guard run (prepush-guard.sh) REFUSES (exit 2) on a bad table. `prepush-guard.sh --plan` only WARNS
(it plans with the default 60 s per suite) and is reached only from `--list-stale` (the land-lock preflight) and from plans.sh; land-lock.sh reads a bad table as an
`unknown` stale weight (no inside-the-lock refresh: released, refreshed outside), and the push that follows is refused by the guard. prepush-registry.sh refuses (exit 2).

CLI:  python3 -I -B scripts/weights-validate.py FILE    exit 0 valid; exit 2 and the reason on stderr for an unreadable or invalid file.
Import (by path, since `python3 -I` has no script dir on sys.path): load_weights(path) -> {suite: float}; raises ValueError.
"""
import re
import sys

# weights-py:begin (this block is copied VERBATIM into scripts/shard-model.py and scripts/time-budget-check.py as their lone-copy fallback; the selftest pins the copies)
MIN_WEIGHT = 1
MAX_WEIGHT = 1e300
BAD_BYTE = re.compile(rb"[^\t -~]")
SKIP = re.compile(r"[ \t]*(#.*)?")
NUMBER = re.compile(r"[0-9]+(\.[0-9]+)?")


def load_weights(path):
    rows = {}
    try:
        with open(path, "rb") as f:
            data = f.read()
    except OSError as e:
        raise ValueError("cannot read %s: %s" % (path, e))
    lines = data.split(b"\n")
    if lines and lines[-1] == b"":
        lines.pop()
    for n, rawb in enumerate(lines, 1):
        if BAD_BYTE.search(rawb):
            raise ValueError("%s:%d: a byte outside TAB and printable ASCII (CR, NEL, U+2028, non-ASCII, control): %r" % (path, n, rawb))
        raw = rawb.decode("latin-1")  # every byte is printable ASCII or TAB here (BAD_BYTE above), so this is exact
        if SKIP.fullmatch(raw):
            continue
        parts = raw.split("\t")
        if len(parts) != 2 or not parts[0] or not NUMBER.fullmatch(parts[1]):
            raise ValueError("%s:%d: malformed row: %s" % (path, n, raw))
        v = float(parts[1])
        if v < MIN_WEIGHT:
            raise ValueError("%s:%d: weight below %d s (a suite never costs 0): %s" % (path, n, MIN_WEIGHT, raw))
        if v > MAX_WEIGHT:
            raise ValueError("%s:%d: weight above %g: %s" % (path, n, MAX_WEIGHT, raw))
        rows[parts[0]] = v
    if not rows:
        raise ValueError("%s: no weight row (an empty or comment-only file is refused)" % path)
    return rows
# weights-py:end


def main(argv):
    if len(argv) != 1:
        print("usage: weights-validate.py FILE", file=sys.stderr)
        return 2
    try:
        load_weights(argv[0])
    except ValueError as e:
        print("weights-validate: " + str(e), file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
