#!/usr/bin/env python3
"""keepcell.py <answer-file> <dest> [cap-bytes]   write the agent's answer for a human to read, scrubbed and capped (stdlib only).

run.sh calls this for EVERY cell, after the staged credential has been redacted from the answer (lib/redact.py scan-file: that stays the
only judge of the credential itself). This adds what a reader must not see in a kept file and redact.py does not look for. IT IS A BOUNDING SCRUB, NOT A GUARANTEE: the patterns
below cut the usual leaks, an answer can still carry something they do not name, so the kept files stay LOCAL (results/ is git-ignored) and
are never to be pasted outward unread. What it removes:
  - the VALUE of every environment variable whose NAME has a secret-looking SEGMENT (the name split on `_`: KEY|TOKEN|SECRET|PASSWORD|PASS|
    AUTH|COOKIE|SESSION|CREDENTIAL, plural allowed, so API_KEY yes, MONKEY_MODE no) AND whose value is long/rare enough to be one: >= 8 chars
    and not a common literal (true/false/yes/no/on/off/none/null/a number). A SHORT value under a secret-looking name is NOT redacted in the
    text, and the row gets no special mark for it (a deliberate gap: replacing "true" everywhere damaged the evidence more than it protected).
    It includes the variables run.sh exports for the adapter. Common values (LANG, TERM, SHELL, PATH parts) are NOT touched;
  - the user name of the machine and any home path (/Users/<x>, /home/<x>, the real $HOME; a name with spaces too);
  - sandbox paths: /tmp/..., /private/tmp/..., /var/folders/... , /private/var/folders/...;
  - e-mail addresses, PEM blocks (an unterminated one to the end of the text), user:password@ in a URL, secret-named query
    parameters (?token=, &key=, api_key, secret, password, auth, sig, session ...);
  - strings shaped like a secret: well-known prefixes (sk-, ghp_/gho_/..., AKIA, xox?-, JWT), `Bearer <token>`, and any 32+ character run
    of [A-Za-z0-9_+=-] (NO "/": a path is cut at its slashes, so a file path is never taken as a secret) that is hex-with-a-digit or
    mixed-case-with-a-digit (this also takes a 40-hex commit id: the safe side, on purpose). RESIDUAL GAP: a base64 secret whose "/" falls
    every < 32 chars, and an all-lowercase non-hex secret, are not caught here; a CamelCase identifier of 32+ chars with a digit is.
The text is cut to cap-bytes (default 65536) AFTER the scrub, on a UTF-8 boundary, with the marker `[truncated at <cap> bytes]`. The dir is
0700 and the file 0600 whatever the umask.
A missing/unreadable/empty answer writes a one-line file `# no answer: <reason>` (reason from the KEEPCELL_REASON environment variable that
run.sh sets: timeout / host exit N; else "unknown"), never an empty file. The destination is created exclusively: an existing file is
REFUSED, never overwritten. Exit 0 written, 1 usage, 2 the destination could not be written, 3 the destination already exists.
"""
import getpass
import os
import pwd
import re
import sys

CAP = 65536
TOKENS = [
    re.compile(r"sk-[A-Za-z0-9_-]{16,}"),
    re.compile(r"gh[pousr]_[A-Za-z0-9]{20,}"),
    re.compile(r"AKIA[0-9A-Z]{16}"),
    re.compile(r"xox[abprs]-[A-Za-z0-9-]{10,}"),
    re.compile(r"eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]*"),
    re.compile(r"(?i)(bearer\s+)[A-Za-z0-9._~+/=-]{16,}"),
]
LONG = re.compile(r"[A-Za-z0-9_+=-]{32,}")


def _secret_run(run):
    if not re.search(r"[0-9]", run):
        return False
    hexish = re.fullmatch(r"[0-9a-fA-F_-]+", run) is not None and re.search(r"[a-fA-F]", run) is not None
    mixed = re.search(r"[a-z]", run) is not None and re.search(r"[A-Z]", run) is not None
    return hexish or mixed

HOMES = re.compile(r"/(?:Users|home)/(?:[^/\s\"'`:;,)]+(?: [^/\s\"'`:;,)]+){0,2}(?=/)|[^/\s\"'`:;,)]+)")
SECRET_NAME = re.compile(r"(?i)(?:^|_)(?:KEY|TOKEN|SECRET|PASSWORD|PASS|AUTH|COOKIE|SESSION|CREDENTIAL)S?(?:_|$)")
ENV_MIN = 8
COMMON_VALUES = {"true", "false", "yes", "no", "on", "off", "none", "null"}


def _env_secret(v):
    return len(v) >= ENV_MIN and v.lower() not in COMMON_VALUES and re.fullmatch(r"[0-9.+-]+", v) is None

PEM = re.compile(r"-----BEGIN [A-Z0-9 ]+-----.*?(?:-----END [A-Z0-9 ]+-----|\Z)", re.S)
URL_USERINFO = re.compile(r"(?i)(\b[a-z][a-z0-9+.-]*://)[^/\s:@]+:[^/\s@]+@")
QUERY = re.compile(r"(?i)([?&;](?:[a-z0-9_.-]*(?:token|key|secret|password|passwd|pwd|auth|sig|signature|session)[a-z0-9_.-]*)=)[^&\s\"'#<>]+")
EMAIL = re.compile(r"(?<![A-Za-z0-9._%+-])[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}")
SANDBOX = re.compile(r"(?:/private)?/(?:tmp|var/folders)/[^\s\"'`:;,)]*")


def scrub(text):
    names = set()
    for v in (os.environ.get("USER"), os.environ.get("LOGNAME")):
        if v:
            names.add(v)
    try:
        names.add(getpass.getuser())
        names.add(pwd.getpwuid(os.getuid()).pw_name)
    except Exception:  # noqa: BLE001 -- no passwd entry in a container: the env names above still count
        pass
    home = os.environ.get("HOME", "")
    if len(home) >= 3 and home != "/":
        text = text.replace(home, "[HOME]")
    text = PEM.sub("[PEM]", text)
    text = URL_USERINFO.sub(lambda m: m.group(1) + "[REDACTED]@", text)
    text = QUERY.sub(lambda m: m.group(1) + "[REDACTED]", text)
    for v in sorted({v for k, v in os.environ.items() if SECRET_NAME.search(k) and _env_secret(v)}, key=len, reverse=True):
        text = text.replace(v, "[ENV]")
    text = HOMES.sub("[HOME]", text)
    text = SANDBOX.sub("[TMP]", text)
    text = EMAIL.sub("[EMAIL]", text)
    for n in sorted((n for n in names if len(n) >= 3), key=len, reverse=True):
        text = re.sub(r"(?<![A-Za-z0-9_])" + re.escape(n) + r"(?![A-Za-z0-9_])", "[USER]", text)
    for rx in TOKENS:
        text = rx.sub(lambda m: (m.group(1) if m.lastindex else "") + "[REDACTED]", text)
    text = LONG.sub(lambda m: "[REDACTED]" if _secret_run(m.group(0)) else m.group(0), text)
    return text


def main():
    if len(sys.argv) not in (3, 4):
        print("usage: keepcell.py <answer-file> <dest> [cap-bytes]", file=sys.stderr)
        return 1
    src, dest = sys.argv[1], sys.argv[2]
    cap = int(sys.argv[3]) if len(sys.argv) == 4 else CAP
    try:
        with open(src, "rb") as f:
            raw = f.read()
    except OSError:
        raw = b""
    text = scrub(raw.decode("utf-8", "replace"))
    if not text.strip():
        reason = re.sub(r"[^\x20-\x7e]", " ", os.environ.get("KEEPCELL_REASON", "") or "unknown")[:200]
        text = "# no answer: %s\n" % scrub(reason)
    data = text.encode("utf-8")
    if len(data) > cap:
        marker = ("\n[truncated at %d bytes]\n" % cap).encode()
        data = data[:max(cap - len(marker), 0)].decode("utf-8", "ignore").encode("utf-8") + marker
    try:
        d = os.path.dirname(os.path.abspath(dest))
        made = [x for x in (os.path.dirname(d), d) if not os.path.isdir(x)]
        os.makedirs(d, exist_ok=True)
        for x in made:
            os.chmod(x, 0o700)   # a dir WE created: owner only, whatever the umask (an existing results dir is left as it is)
        fd = os.open(dest, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd, "wb") as f:
            os.fchmod(f.fileno(), 0o600)
            f.write(data)
    except FileExistsError:
        print("keepcell: refusing to overwrite %s (a cell of that name was already kept)" % os.path.basename(dest), file=sys.stderr)
        return 3
    except OSError as e:
        print("keepcell: cannot write %s: %s" % (os.path.basename(dest), e.strerror), file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
