#!/usr/bin/env python3
"""faildump.py <dest> <raw-stream> <stderr-file> <note>   keep the evidence of a FAILED cell (stdlib only).

Called by the host adapters (hosts/codex.sh, hosts/claude.sh) when a cell failed (a stream error, a non-zero CLI exit), only when
run.sh set EVAL_FAIL_DUMP to a file OUTSIDE the cell. It writes ONE bounded text file: the parser's note, the first 8 KiB and the last
24 KiB of the CLI's raw stdout, the last 8 KiB of its stderr, so the next occurrence of `stream-invalid` is diagnosable (which line, what
it held). Bytes that are not UTF-8 are shown as \\xNN, never dropped. The file is created O_EXCL, mode 0600; it contains nothing the
adapter did not read from those two captures: no environment, no argv, no headers. run.sh then redacts it with the credential scan and
lib/keepcell.py (env values, secret-shaped strings, home paths) before it keeps it as <cell>.stream.txt. Never fails the cell: exit 0 always.
"""
import os
import sys

HEAD, TAIL, ERR = 8192, 24576, 8192


def _read(path):
    try:
        with open(path, "rb") as f:
            return f.read()
    except OSError:
        return b""


def _txt(b):
    return b.decode("utf-8", "backslashreplace")


def main():
    dest, raw, errf, note = sys.argv[1:5]
    data, err = _read(raw), _read(errf)
    parts = ["== note ==\n%s\n" % " ".join(note.split())[:400], "== stream: %d bytes, %d lines ==\n" % (len(data), data.count(b"\n"))]
    if len(data) <= HEAD + TAIL:
        parts.append(_txt(data))
    else:
        parts.append(_txt(data[:HEAD]) + "\n== ... %d bytes omitted ... ==\n" % (len(data) - HEAD - TAIL) + _txt(data[-TAIL:]))
    parts.append("\n== stderr: %d bytes (last %d) ==\n%s\n" % (len(err), ERR, _txt(err[-ERR:])))
    try:
        fd = os.open(dest, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write("".join(parts))
    except OSError as e:
        print("faildump: not written (%s)" % type(e).__name__, file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
