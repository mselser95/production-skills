#!/usr/bin/env python3
"""keepcell.py <answer-file> <dest> [cap-bytes]   write the agent's answer for a human to read, scrubbed and capped (stdlib only).

run.sh calls this for EVERY cell, after the staged credential has been redacted from the answer (lib/redact.py scan-file: that stays the
only judge of the credential itself). This adds what a reader must not see in a kept file and redact.py does not look for. IT IS A BOUNDING SCRUB, NOT A GUARANTEE: the patterns
below cut the usual leaks, an answer can still carry something they do not name, so the kept files stay LOCAL (results/ is git-ignored) and
are never to be pasted outward unread. What it removes:
  - the VALUE of every environment variable whose NAME looks secret. Two forms: (1) a whole `_`-delimited SEGMENT of the name is KEY|TOKEN|
    SECRET|PASSWORD|PASS|AUTH|COOKIE|SESSION|CREDENTIAL (plural ok: API_KEY, DB_PASSWORD yes, MONKEY_MODE no): any value of >= 6 chars that
    is not a common literal (true/false/yes/no/on/off/none/null/a number); the floor 6 is what 66286c08 effectively kept for real secrets
    while a 1-5 char value (a flag, a port) stays readable; (2) the name merely CONTAINS KEY|PASS|AUTH|TOKEN|SECRET|SESSION|CRED (APIKEY,
    PASSWD, SESSIONID): only a value of >= 8 chars that looks random (below; digit + entropy + not wordy, measured 98.5-100 % on 28-31 char alnum values, lower for 8-15 chars), so MONKEY_MODE=true and AUTHOR_NAME=alice stay. A short
    value under a secret name is NOT redacted and the row gets no mark. It includes the variables run.sh exports for the adapter. Common
    values (LANG, TERM, SHELL, PATH parts) are NOT touched;
  - the user name of the machine and any home path (/Users/<x>, /home/<x>, the real $HOME; a name with spaces too);
  - sandbox paths: /tmp/..., /private/tmp/..., /var/folders/... , /private/var/folders/...;
  - e-mail addresses, PEM blocks (an unterminated one to the end of the text), user:password@ in a URL, secret-named query
    parameters (?token=, &key=, api_key, secret, password, auth, sig, session ...);
  - strings shaped like a secret: well-known prefixes (sk-, ghp_/gho_/..., AKIA, xox?-, JWT), `Bearer <token>`, and any 32+ character run
    of [A-Za-z0-9_+/=-] that LOOKS RANDOM (looks_random below) and is not path-shaped. looks_random: pure hex -> yes (a 40-hex commit id too,
    on purpose); else it needs a digit, Shannon entropy >= 3.0 bits/char (repeats like aaaa1111 are not secrets) and it must NOT be wordy.
    Wordy = the alphabetic bigrams are >= 45 % common English/programming pairs (BIGRAMS) AND >= 28 % of the letters are vowels: a snake_case,
    kebab-case, camelCase identifier or a nested path of words is wordy, random base64/base32/[a-z0-9] is not. Path-shaped = also the run is
    glued to a dot-name: preceded by "." or followed by ".<alnum>" (a file extension). Measured on generated samples (400-6000 per row):
      entropy bits/char (min/mean): b64-40 4.33/4.78, url64-40 4.25/4.78, [a-z0-9]-40 3.96/4.44, base32-32 3.63/4.19, hex-40 3.25/3.70,
      long identifiers up to 4.4 and paths up to 4.2: ENTROPY ALONE DOES NOT SEPARATE them (so 4.0 is not usable), the wordiness test does:
      random tokens are wordy 0.05-0.3 % of the time, identifiers/paths are not wordy 0.06 % of the time.
    RESIDUAL GAPS: a nested path of NUMERIC or abbreviated segments (2026/12/07/x86/...) is redacted; a secret that is an English-looking
    passphrase with digits, or is followed directly by ".<alnum>", is kept; a pure-hex 32+ run is always redacted.
The text is cut to cap-bytes (default 65536) AFTER the scrub, on a UTF-8 boundary, with the marker `[truncated at <cap> bytes]`. The dir is
0700 and the file 0600 whatever the umask.
A missing/unreadable/empty answer writes a one-line file `# no answer: <reason>` (reason from the KEEPCELL_REASON environment variable that
run.sh sets: timeout / host exit N; else "unknown"), never an empty file. The destination is created exclusively: an existing file is
REFUSED, never overwritten. Exit 0 written, 1 usage, 2 the destination could not be written, 3 the destination already exists.
"""
import collections
import getpass
import math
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
    re.compile(r"(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]{8,4096}\.[A-Za-z0-9_-]{8,4096}\.[A-Za-z0-9_-]{0,4096}"),   # the lookbehind: one start per run (linear)
    re.compile(r"(?i)(bearer\s+)[A-Za-z0-9._~+/=-]{16,}"),
]
LONG = re.compile(r"[A-Za-z0-9_+/=-]{32,}")
BIGRAMS = frozenset("th he in er an re nd at on nt ha es st en ed to it ou ea hi is or ti as te et ng of al de se le sa si ar ve ra ld ur ri ro ic "
                    "ne ce me co ta ll ma ly ch pe ct ca ns io om el la il ol us di ge no ec ss ac ut tr pr rs rt ex sn ap ps ho ot ga wa ay ew ad "
                    "id um ui ud ep pl up ov rd ie ki ke ba bo bu fu un nc rm rn mo pa po pu do da du".split())


def _entropy(run):
    n = len(run)
    return -sum(c / n * math.log2(c / n) for c in collections.Counter(run).values())


def _wordy(run):
    pairs = [run[i:i + 2].lower() for i in range(len(run) - 1) if run[i].isalpha() and run[i + 1].isalpha()]
    letters = [c for c in run.lower() if c.isalpha()]
    if not pairs or not letters:
        return False
    return sum(p in BIGRAMS for p in pairs) / len(pairs) >= 0.45 and sum(c in "aeiouy" for c in letters) / len(letters) >= 0.28


def _looks_random(v):
    if re.fullmatch(r"[0-9a-fA-F]+", v) and len(v) >= 16 and re.search(r"[0-9]", v):
        return True
    if not re.search(r"[0-9]", v):
        return False
    return _entropy(v) >= 3.0 and not _wordy(v)


def _long_run(m):
    run, t = m.group(0), m.string
    s0, e0 = m.span()
    if (s0 > 0 and t[s0 - 1] == ".") or re.match(r"\.[A-Za-z0-9]", t[e0:e0 + 2]):
        return run   # glued to a dot-name: a file path / dotted identifier
    return "[REDACTED]" if _looks_random(run) else run


HOMES = re.compile(r"/(?:Users|home)/(?:[^/\s\"'`:;,)]+(?: [^/\s\"'`:;,)]+){0,2}(?=/)|[^/\s\"'`:;,)]+)")
SECRET_NAME = re.compile(r"(?i)(?:^|_)(?:KEY|TOKEN|SECRET|PASSWORD|PASS|AUTH|COOKIE|SESSION|CREDENTIAL)S?(?:_|$)")
SECRET_SUBSTR = re.compile(r"(?i)KEY|PASS|AUTH|TOKEN|SECRET|SESSION|CRED")
ENV_MIN = 6
ENV_MIN_SUBSTR = 8
COMMON_VALUES = {"true", "false", "yes", "no", "on", "off", "none", "null"}


def _env_secret(v):
    return len(v) >= ENV_MIN and v.lower() not in COMMON_VALUES and re.fullmatch(r"[0-9.+-]+", v) is None


def _env_secret_substr(v):
    return len(v) >= ENV_MIN_SUBSTR and v.lower() not in COMMON_VALUES and re.fullmatch(r"[0-9.+-]+", v) is None and _looks_random(v)


PEM = re.compile(r"-----BEGIN [A-Z0-9 ]+-----.*?(?:-----END [A-Z0-9 ]+-----|\Z)", re.S)
URL_USERINFO = re.compile(r"(?i)(\b[a-z][a-z0-9+.-]{0,31}://)[^/\s:@]{1,256}:[^/\s@]{1,256}@")   # bounded: linear
QUERY = re.compile(r"(?i)([?&;](?:[a-z0-9_.-]{0,64}(?:token|key|secret|password|passwd|pwd|auth|sig|signature|session)[a-z0-9_.-]{0,64})=)[^&\s\"'#<>]+")
EMAIL = re.compile(r"(?<![A-Za-z0-9._%+-])[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9-]{1,63}(?:\.[A-Za-z0-9-]{1,63}){0,8}\.[A-Za-z]{2,24}")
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
    envs = {v for k, v in os.environ.items() if SECRET_NAME.search(k) and _env_secret(v)} | \
        {v for k, v in os.environ.items() if SECRET_SUBSTR.search(k) and not SECRET_NAME.search(k) and _env_secret_substr(v)}
    for v in sorted(envs, key=len, reverse=True):
        text = text.replace(v, "[ENV]")
    text = HOMES.sub("[HOME]", text)
    text = SANDBOX.sub("[TMP]", text)
    text = EMAIL.sub("[EMAIL]", text)
    for n in sorted((n for n in names if len(n) >= 3), key=len, reverse=True):
        text = re.sub(r"(?<![A-Za-z0-9_])" + re.escape(n) + r"(?![A-Za-z0-9_])", "[USER]", text)
    for rx in TOKENS:
        text = rx.sub(lambda m: (m.group(1) if m.lastindex else "") + "[REDACTED]", text)
    text = LONG.sub(_long_run, text)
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
