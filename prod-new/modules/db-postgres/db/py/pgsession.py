"""pgsession.py - one long-lived psql session driven over pipes (standard library only).

Why psql and not a driver: the module's own client approach is psql (db-bootstrap-test.sh, the exporter
role checks). The migration runner and the outbox relay need a SESSION that holds a transaction open across
several statements (the relay's row locks live exactly as long as its transaction), which a one-shot
`psql -c` cannot do. This class keeps one psql child, sends SQL, and reads until a sentinel line.

How a session is started is the CALLER's argv: `["docker","exec","-i",C,"sh","-c","... exec psql ..."]`
for the live lane, a plain `psql` elsewhere. The password never appears here: the argv (or the shell it
starts) reads it from a secret file, as the module's other scripts do. psql writes errors to
stderr and rows to stdout; Popen merges the CHILD's two streams into one pipe, which keeps their order. Through
`docker exec` that is not enough (the client demultiplexes the two streams and writes them separately), so the
shell inside the container must merge them: `... exec psql ... 2>&1`. The constructor proves it with a probe
error and refuses a session that does not deliver the error in the same answer.

Protocol: every call writes the statements, then `\\echo <token>` and reads lines until the token. A server
error appears as a line `ERROR:  ...` (psql, VERBOSITY terse); query() raises PsqlError with that text
and the lines read. The session stays usable afterwards (after an error inside a transaction the caller
must ROLLBACK). A session that ends (server gone, connection killed, process killed) raises PsqlError
with `gone=True`; nothing is retried here.

Data rows are the caller's job to keep unambiguous: use one JSON document per row
(`SELECT json_build_object(...)::text`), which escapes newlines and control characters.
"""
import os
import select
import subprocess
import time


class PsqlError(Exception):
    def __init__(self, msg, lines=(), gone=False):
        super().__init__(msg)
        self.lines = list(lines)
        self.gone = gone


def lit(s):
    """A text literal. Refuses NUL (the server would). standard_conforming_strings is on (the default)."""
    if "\x00" in s:
        raise ValueError("NUL in a text literal")
    return "'" + s.replace("'", "''") + "'"


class Session:
    def __init__(self, argv, timeout=30.0):
        self.argv = list(argv)
        self.timeout = timeout
        self.p = subprocess.Popen(self.argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT, bufsize=0, close_fds=True)
        self._buf = b""
        self._n = 0
        # a first round trip proves the connection works, and a deliberate error proves that error text and data
        # share ONE ordered stream (see the module docstring: without it an error can surface in the NEXT answer)
        self.query("\\set VERBOSITY terse\n\\set ON_ERROR_STOP off\nSELECT 1;")
        try:
            self.query("SELECT 1/0;")
        except PsqlError as e:
            if "division by zero" not in str(e):
                raise PsqlError("the psql session does not deliver errors in order: %s" % e, gone=True)
        else:
            raise PsqlError("the psql session does not deliver errors in order: the probe error never arrived "
                            "(put `2>&1` after psql inside the shell that docker exec runs)", gone=True)

    def _readline(self, deadline):
        fd = self.p.stdout.fileno()
        while b"\n" not in self._buf:
            left = deadline - time.monotonic()
            if left <= 0:
                self.kill()
                raise PsqlError("timeout: no answer from psql within %.1fs" % self.timeout, gone=True)
            r, _, _ = select.select([fd], [], [], left)
            if not r:
                continue
            chunk = os.read(fd, 65536)
            if not chunk:
                raise PsqlError("the psql session ended", gone=True)
            self._buf += chunk
        line, self._buf = self._buf.split(b"\n", 1)
        return line.decode("utf-8", "replace")

    def query(self, sql, timeout=None):
        """Run `sql`, return the output lines (data and notices). Raises PsqlError on a server error."""
        if self.p.poll() is not None:
            raise PsqlError("the psql session is not running", gone=True)
        self._n += 1
        token = "__pgs_%d_%d__" % (os.getpid(), self._n)
        try:
            text = sql.rstrip()
            if not text.endswith(";"):
                text += ";"          # an unterminated statement would swallow the sentinel meta-command
            self.p.stdin.write((text + "\n\\echo " + token + "\n").encode())
        except (BrokenPipeError, OSError):
            raise PsqlError("the psql session ended", gone=True)
        deadline = time.monotonic() + (self.timeout if timeout is None else timeout)
        lines = []
        while True:
            ln = self._readline(deadline)
            if ln == token:
                break
            lines.append(ln)
        errs = [x for x in lines if x.startswith("ERROR:") or x.startswith("FATAL:") or x.startswith("psql: error")]
        if errs:
            raise PsqlError(errs[0], lines, gone=any(x.startswith("FATAL:") for x in errs))
        return lines

    def kill(self):
        try:
            self.p.kill()
        except OSError:
            pass

    def close(self):
        try:
            self.p.stdin.close()
        except OSError:
            pass
        try:
            self.p.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.kill()
            self.p.wait()
