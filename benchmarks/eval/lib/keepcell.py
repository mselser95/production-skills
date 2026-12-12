#!/usr/bin/env python3
"""keepcell.py <answer-file> <dest> [cap-bytes]   write the agent's answer for a human to read, scrubbed and capped (stdlib only).

run.sh calls this for EVERY cell, after the staged credential has been redacted from the answer (lib/redact.py scan-file: that stays the
only judge of the credential itself). This adds what a reader must not see in a kept file and redact.py does not look for. IT IS A BOUNDING SCRUB, NOT A GUARANTEE: the patterns
below cut the usual leaks, an answer can still carry something they do not name, so the kept files stay LOCAL (results/ is git-ignored) and
are never to be pasted outward unread. What it removes:
  - the VALUE of every environment variable whose NAME looks secret. DESIGN RULE: when in doubt REDACT (a lost path is an annoyance, a kept
    secret is a leak); sparing is a narrow, explicit exception. (1) a whole `_` SEGMENT of the name is KEY|TOKEN|SECRET|PASSWORD|PASSWD|PWD|
    PASS|AUTH|COOKIE|SESSION|CREDENTIAL (plural ok): any value of >= 6 chars that is not a common literal or a plain number; (2) the name
    merely CONTAINS KEY|PASS|AUTH|TOKEN|SECRET|SESSION|CRED|PWD (PGPASSWORD, APIKEY, SESSIONID, MONKEY_FARM): any value of >= 8 chars that is
    not a common literal or a plain number. ACCEPTED COST: KEYBOARD_LAYOUT=qwertyuiop is redacted. A short value (1-5 chars, or 6-7 under a
    substring-only name) and MONKEY_MODE=true are not, and the row gets no mark. Includes the variables run.sh exports for the adapter;
  - the same names written in the TEXT (`PASSWORD=x`, `PGPASSWORD: x`, `passwd = x`, no variable set): NAMEVAL redacts the value when it is
    8+ chars and the name has a whole secret segment or contains PASSWORD/PASSWD/SECRET/TOKEN/APIKEY. Spared: common literals, plain
    numbers, `$VAR`/`${X}`, `$(cmd args)` (balanced, command-like: _cmdsubst), one repeated char (`********`, `xxxxxxxx`), `os.environ[...]`/getenv/process.env, and `<placeholder>`.
    `changeme` is redacted;
  - the user name of the machine and any home path (/Users/<x>, /home/<x>, the real $HOME; a name with spaces too);
  - sandbox paths: /tmp/..., /private/tmp/..., /var/folders/... , /private/var/folders/...;
  - e-mail addresses, PEM blocks (an unterminated one to the end of the text), user:password@ in a URL, secret-named query
    parameters (?token=, &key=, api_key, secret, password, auth, sig, session ...);
  - strings shaped like a secret: well-known prefixes (sk-, ghp_/gho_/..., AKIA, xox?-, JWT), `Bearer <token>`, a DOTTED chain of 6+ char
    parts (`<id>.<signature>`, 32+ chars joined) that looks random, and any 32+ character run of [A-Za-z0-9_+/=-] that LOOKS RANDOM.
    looks_random: hex digits and dashes with 16+ hex digits (hex, UUID) -> yes whatever its letters; else a digit, Shannon entropy >= 3.0
    bits/char and NOT wordy. Wordy = >= 45 % of the alphabetic bigrams are common English/programming pairs (BIGRAMS), >= 28 % of the letters
    are vowels, <= 15 % digits, and the letters are not all a-f. The only sparing exception for a random-looking run (_glued_path): it is
    followed by `.<1-5 lowercase letters>` that end the word (a file extension) AND is wordy or is a path of short/word-like segments (not 9+ chunks of 1-3 chars, _segments_ok). A PRECEDING dot never spares.
    Measured entropy bits/char (min/mean): b64-40 4.33/4.78, url64-40 4.25/4.78, [a-z0-9]-40 3.96/4.44, base32-32 3.63/4.19, hex-40
    3.25/3.70, identifiers up to 4.4, paths up to 4.2: entropy alone does not separate them, wordiness does (see selftest 7ay for rates).
    RESIDUAL GAPS: a dotted chain with a part under 6 chars or under 32 chars joined; a wordy secret (an English passphrase with digits);
    a deep numeric path without a lowercase extension is redacted.
EVIDENCE IS NOT LOST TO THE CAP: when the scrubbed text is longer than cap-bytes, the whole scrubbed text is ALSO written gzip-compressed to
`<dest>.gz` (0600, byte-identical after gunzip to the scrub of the input), up to KEEPCELL_FULL_CAP bytes (default 8 MiB); past that the .gz text ends
with the marker `[truncated at <n> bytes]` and a stderr line says so (never silent). `${VAR}` / `${VAR:?msg}` interpolations are never redacted.
The text is cut to cap-bytes (default 65536) AFTER the scrub, on a UTF-8 boundary, with the marker `[truncated at <cap> bytes]`. The dir is
0700 and the file 0600 whatever the umask.
A missing/unreadable/empty answer writes a one-line file `# no answer: <reason>` (reason from the KEEPCELL_REASON environment variable that
run.sh sets: timeout / host exit N; else "unknown"), never an empty file. The destination is created exclusively: an existing file is
REFUSED, never overwritten. Exit 0 written, 1 usage, 2 the destination could not be written, 3 the destination already exists.
"""
import collections
import gzip
import getpass
import math
import os
import pwd
import re
import string
import sys

CAP = 65536
FULLCAP = 8 * 1024 * 1024   # the gzip sibling of a kept file that the readable cap cut: the whole scrubbed text up to here, a marker when it is hit
INTERP = re.compile(r"\$\{([A-Za-z_][A-Za-z0-9_]*)(:?[-?+=])([^}\n]{0,200})(\}?)")   # ${VAR}-family with an operator: the part after it is a VALUE (default / message) and gets the secret test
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
    if not pairs or not letters or all(c in "abcdef" for c in letters):
        return False   # hex-looking letters (a UUID, a hash): ~33 % vowels by chance, never "words"
    if sum(c.isdigit() for c in run) > 0.15 * len(run):
        return False   # an identifier or a path has few digits; a token has 15-60 %
    return sum(p in BIGRAMS for p in pairs) / len(pairs) >= 0.45 and sum(c in "aeiouy" for c in letters) / len(letters) >= 0.28


def _looks_random(v):
    if re.fullmatch(r"[0-9a-fA-F-]+", v) and sum(c in string.hexdigits for c in v) >= 16:
        return True   # hex, a UUID (dashes), a hash: whatever its letters
    if not re.search(r"[0-9]", v):
        return False
    return _entropy(v) >= 3.0 and not _wordy(v)


DIRWORDS = frozenset("""
    adapter adapters admin alerts ansible api apis app application apps archive archives assets auth
    backend backup backups base bases bench benchmark benchmarks bin build cache cargo certs chart
    charts cli client clients cmd cmds command commands common component components compose conf config
    config-map configs contrib controller controllers core dashboards data database databases db default defaults deploy
    deployment deployments deprecated desktop dev device devices dist dist-packages doc docker docs documentation domain
    driver drivers e2e engine engines entities entity env environments event events example examples external
    extra extras fixture fixtures fonts frontend gen generated github gitlab golang gradle guide guides
    hack handler handlers helm helper helpers hooks i18n icons image images include includes infra
    infrastructure integration internal java jobs kernel keys kotlin kubernetes lang layout layouts legacy lib
    libs load local locales log logs main manifest manifests maven memory message messages metrics
    middleware migration migrations misc mobile mock mocks model models module modules monitoring net network
    networking new node node_modules npm observability old ops other output outputs overlays package packages
    pages perf pkg platform platforms plugin plugins policies policy port ports process processes prod
    profile profiles proto protos public python queue queues reference references release releases report reports
    repositories repository resource resources result results router routes ruby rules runtime rust sample samples
    scala schema schemas scratch script scripts secrets security server servers service services settings shared
    shell site-packages smoke snapshot snapshots spec specs src staging static storage store stress style
    styles support system systems target telemetry temp template templates terraform test testdata tests third_party
    thirdparty tmp tooling tools tracing tutorials types unit usecases user users util utils vendor
    venv view views web webpack worker workers workflows www
""".split())


def _segment_ok(seg):
    """A `/` segment a deep path may have: empty (leading slash), 1-4 digits, 1-3 alphanumerics (v2, x86, src), or word-like."""
    if seg == "" or re.fullmatch(r"[0-9]{1,4}|[A-Za-z0-9_-]{1,3}|[a-z]{2,8}[0-9]{1,3}|v[0-9]{1,2}(?:alpha|beta)[0-9]{1,2}", seg):   # + a Kubernetes API version (v1beta1): also lib64, amd64, python3; measured 0/300000 random 4-8 char lb32/lc36/hex pieces
        return True
    if seg.lower() in DIRWORDS:   # a common directory / file-stem word (a LIST, not a shape: `[a-z]{4,}` spared 1 % of lowercase base32 secrets cut in 4-char pieces)
        return True
    pairs = [seg[i:i + 2].lower() for i in range(len(seg) - 1) if seg[i].isalpha() and seg[i + 1].isalpha()]
    return bool(pairs) and sum(c.isdigit() for c in seg) <= 0.15 * len(seg) and sum(p in BIGRAMS for p in pairs) / len(pairs) >= 0.45


JOIN_MIN = 24


def _segments_ok(run):
    """Every `/` segment is ok AND the run is not a secret cut into short pieces. The SHORT segments (1-3 chars of [A-Za-z0-9_-], digit-only ones
    included) are joined without the slashes; if the join is JOIN_MIN (24)+ chars AND _looks_random (entropy, a digit, not
    wordy) the run is not spared (a join of digits ONLY is a numeric path: spared). A chunked base32 / [a-z0-9] / base64url secret joins back to the secret; `a/b/c/.../x.go`, `v2/x86/api/v1/db`,
    `2026/12/07/0042/a/b/report.json` join to a short or low-entropy string. BELOW 24 joined chars a chunked secret is spared (accepted: a run of
    32+ chars with so few secret chars is mostly slashes). MEASURED (_chunked below): 27 cells of 200 chunked base32 / [a-z0-9] / base64url secrets of 32-64 chars in 1-, 2-, 3-char segments with 0-2 digit-only
    segments inserted, plus 8 and 9 x 3-char secrets (joined 24/27, 0-2 digit segments): every cell >= 198/200 redacted (7x3 = 21 joined chars: spared).
    Realistic paths from common short dir names (usr lib lib64 bin etc var opt src pkg cmd api v1 v2 db sql tx io fs net os ui js css img doc app x86 arm
    amd64 go rs py rb) + a real file name, depth 6-14, 45 per depth, with and without one 4+-letter word dir: 810/810 survive. Counter-set, 200 each:
    single lowercase letters, short dirs + word dirs, dated paths, numeric paths: 200/200. Non-uniform chunking (random widths 1-3): 0/200 redacted
    (accepted gap, see _chunked)."""
    return "/" in run and all(_segment_ok(seg) for seg in run.split("/")) and not _chunked(run)


SHORTDIRS = frozenset("""usr lib bin etc var opt src pkg cmd api db sql tx io fs net os ui js css img doc app x86 x64 arm go rs py rb tmp dev srv mnt sys run man log www web cfg
    conf inc gen out obj vm npm pip env ops cli sdk dat bak old new ts md sh vfs ci cd k8s aws gcp gui lua php cpp hpp dsl rpc cgi res rsc ext std mod gem jar war ear dist""".split())


def _dirlike(seg):
    return seg.lower() in SHORTDIRS or re.fullmatch(r"v[0-9]{1,2}|x[0-9]{2}", seg) is not None


DATE_PIECES = [r"y[0-9]{2}", r"m(?:0[1-9]|1[0-2])", r"d(?:0[1-9]|[12][0-9]|3[01])"]


def _drop_dates(parts):
    """Remove every literal year/month/day triple of THREE CONSECUTIVE segments `y<2 digits>`, `m01-m12`, `d01-d31` (`y24/m07/d15`): they are treated like digit-only
    pieces (ignored for the cut and the join). Only that exact in-range sequence; the rest of the run is judged as before."""
    out, i = [], 0
    while i < len(parts):
        if i + 2 < len(parts) and all(re.fullmatch(rx, parts[i + j]) for j, rx in enumerate(DATE_PIECES)):
            i += 3
            continue
        out.append(parts[i])
        i += 1
    return out


def _chunked(run):
    """A run cut into short pieces that join back to ONE random string: the 1-3 char segments joined without slashes are JOIN_MIN+ chars, not digits
    only, `_looks_random`, AND the cutting is UNIFORM (at least 80 % of the segments share one width (a ragged tail of 1-2 shorter pieces is still one cut); digit-only segments are ignored for this
    test, so an inserted `042` does not hide the secret) AND fewer than half of the segments are common short directory names (SHORTDIRS, `v2`, `x86`).
    A directory path has varied widths and dictionary names; a pasted credential is cut at one width. Also redacts such a run with NO extension or whose
    own entropy is low (half of its chars are slashes: a 1-char-segment base32 secret reads 2.8 bits/char as a run, 3.6 joined).
    Not caught (accepted): a secret cut at RANDOM widths 1-3, or built from dictionary names. Content-addressed paths (`aa/bb/cc/<hash>`, `.git/objects/ab/...`) ARE redacted (intended). DATES: only a literal in-range `y<2 digits>/m01-m12/d01-d31` triple of three consecutive segments is ignored (a looser `[a-z][0-9]{1,2}` clause spared ~23 % of 2-char hex pieces); other letter+digit pieces are judged as before. KNOWN COSTS (kept as is): real paths with camelCase or consonant-heavy unlisted names among dictionary dirs (`httpClient`, `grpcgw`) are redacted 19-72 % at depth 6-14 (master 21-79 %, so no worse than master)."""
    if "/" not in run:
        return False
    segs = [seg for seg in _drop_dates(run.split("/")) if re.fullmatch(r"[A-Za-z0-9_-]{1,3}", seg)]
    core = [seg for seg in segs if not seg.isdigit()]
    joined = "".join(segs)
    if not core or len(joined) < JOIN_MIN or joined.isdigit():
        return False
    w, cw = collections.Counter(len(seg) for seg in core).most_common(1)[0]
    dw = sum(1 for seg in segs if seg.isdigit() and len(seg) == w)   # a digit-only piece of the dominant width is one more cut piece (a chunk that came out all digits)
    if (cw + dw) * 5 < 4 * (len(core) + dw):   # < 80 % share one width
        return False
    return sum(_dirlike(seg) for seg in core) * 2 < len(core) and _looks_random(joined)


def _glued_path(run, t, e0):
    """The ONLY sparing exception for a run that looks random: it ends a file name, `<run>.<1-5 lowercase letters>` that end the word, AND the
    run is wordy or is a path whose EVERY `/` segment is empty, short, or word-like. The slash COUNT never spares (random base64 has 4+
    slashes, 1.4 % of the time at 64 chars). A PRECEDING dot never spares a run: `ya29.<random>`, `.<random>` are secrets."""
    return re.match(r"\.[a-z]{1,5}(?![A-Za-z0-9])", t[e0:e0 + 8]) is not None and ((_wordy(run) and not _chunked(run)) or _segments_ok(run))


def _long_run(m):
    run = m.group(0)
    if _glued_path(run, m.string, m.end()):
        return run
    return "[REDACTED]" if _looks_random(run) or _chunked(run) else run


DOTTED = re.compile(r"(?<![A-Za-z0-9_+/=.-])[A-Za-z0-9_+/=-]{6,200}(?:\.[A-Za-z0-9_+/=-]{6,200}){1,6}")
NAMEVAL = re.compile(r"(?<![A-Za-z0-9_.-])([A-Za-z0-9_.-]{1,60})([\"']?[ \t]{0,3}[:=][ \t]{0,3}[\"']?)(\$\((?:[^()\n]|\([^()\n]*\)){1,200}\)(?![^\s\"'<>,;])|[^\s\"'<>,;]{8,200})")
SECRETISH_NAME = re.compile(r"(?i)PASSWORD|PASSWD|SECRET|TOKEN|APIKEY")
VARREF = re.compile(r"\$\{?(?:[A-Z_][A-Z0-9_]*|[a-z_][a-z0-9_]*)\}?")   # a shell variable reference only: UPPER_CASE or lower_case, never mixed-case random
CODEREF = re.compile(r"(?i)(?:os\.)?(?:environ|getenv)|process\.env|system\.getenv|env\[")


def _interp_safe(v, msg=False):
    """The default / message of a `${VAR:-v}` / `${VAR:?v}`: empty, short (< 8 chars), a plain number or common literal, or clearly PROSE (words and
    blanks only) is kept; anything else (`Hunter2xyzQ`, 32 random chars) is a value and goes."""
    return not v or len(v) < 8 or not _plain(v) or (" " in v and re.fullmatch(r"[A-Za-z][A-Za-z ,.'-]*", v) is not None) \
        or (msg and re.fullmatch(r"[a-z]{1,24}", v) is not None)   # a one-word message (`:?required`) is lowercase letters only


def _interp(m):
    """`${VAR}` is kept whole; `${VAR<op>v}` keeps the reference and redacts only v when it is not clearly prose. A missing closing brace never spares:
    the first token of the unclosed text is judged as a value."""
    name, op, v, close = m.groups()
    if close:
        return m.group(0) if _interp_safe(v, "?" in op) else "${" + name + op + "[REDACTED]}"
    tok = v.split(None, 1)
    first = tok[0] if tok else ""
    return m.group(0) if _interp_safe(first, "?" in op) else "${" + name + op + "[REDACTED]" + v[len(first):]


def _dotted(m):
    joined = m.group(0).replace(".", "")
    return "[REDACTED]" if len(joined) >= 32 and _looks_random(joined) else m.group(0)


CMDSUBST = re.compile(r"\$\(([a-z_./-]{1,20})(?=[ )])")


def _arg_random(tok):
    """An ARGUMENT of a command substitution that is a secret: 8+ chars, not a path of short/word-like segments, and `_looks_random`, or 12+ chars of
    entropy >= 3.2 that are not wordy (random letters only). `/run/secrets/db`, `secret/app/db`, `--with-decryption` are not."""
    tok = tok.strip("()\"'")
    if len(tok) < 8 or ("/" in tok and _segments_ok(tok)):
        return False
    return _looks_random(tok) or (len(tok) >= 12 and _entropy(tok) >= 3.2 and not _wordy(tok))


def _cmdsubst(v):
    """True iff the whole value `v` is a command substitution that looks like a command: `$(` + a command name (1-20 chars of [a-z_./-]) followed by
    a space or `)`, BALANCED (the closing `)` is the last char and closes the first `(`), and NO argument is a secret (_arg_random). `$(whoami)`,
    `$(cat /run/secrets/db)`, `$(vault kv get -field=password secret/app/db)` pass; `$(` + random alnum, `$(Ab3xQ9...)`, an unclosed `$(...`
    and `$(echo <20 random chars>)` do not. NAMEVAL hands over `$(...)` up to one nested level of parens, with blanks inside, when it closes the value."""
    m = CMDSUBST.match(v)
    if not m or not v.endswith(")"):
        return False
    depth = 0
    for j, c in enumerate(v[1:], 1):
        depth += (c == "(") - (c == ")")
        if depth == 0 and j != len(v) - 1:
            return False
    return depth == 0 and not any(_arg_random(tok) for tok in v[m.end():-1].split())


def _nameval(m):
    """`password: hunter2xyz`, `PGPASSWORD=...` written in the TEXT (no environment variable involved): the value goes when the name has a
    whole secret segment or contains PASSWORD/PASSWD/SECRET/TOKEN/APIKEY and the value is 8+ chars. Kept: common literals, plain numbers,
    `$VAR`/`${..}`, a balanced command substitution that looks like a command (_cmdsubst), a run of one repeated char (`********`, `xxxxxxxx`), a code reference (`os.environ[...]`). `<...>` never matches. `changeme` IS redacted."""
    name, val = m.group(1), m.group(3)
    if val.startswith("${") and INTERP.match(m.string, m.start(3)) is None and re.match(r"\$\{[A-Za-z_][A-Za-z0-9_]*\}", val):
        return m.group(0)   # `${VAR}` alone
    im = INTERP.match(m.string, m.start(3))
    if im and im.group(4) and _interp_safe(im.group(3), "?" in im.group(2)):
        return m.group(0)   # a closed `${VAR<op>prose}`: the interpolation pass already judged its message
    if not (SECRET_NAME.search(name) or SECRETISH_NAME.search(name)):
        return m.group(0)
    if not _plain(val) or VARREF.fullmatch(val) or _cmdsubst(val) or re.fullmatch(r"(.)\1*", val) or CODEREF.match(val):
        return m.group(0)
    return name + m.group(2) + "[REDACTED]"


HOMES = re.compile(r"/(?:Users|home)/(?:[^/\s\"'`:;,)]+(?: [^/\s\"'`:;,)]+){0,2}(?=/)|[^/\s\"'`:;,)]+)")
SECRET_NAME = re.compile(r"(?i)(?:^|_)(?:KEY|TOKEN|SECRET|PASSWORD|PASSWD|PWD|PASS|AUTH|COOKIE|SESSION|CREDENTIAL)S?(?:_|$)")
SECRET_SUBSTR = re.compile(r"(?i)KEY|PASS|AUTH|TOKEN|SECRET|SESSION|CRED|PWD")
ENV_MIN = 6
ENV_MIN_SUBSTR = 8
COMMON_VALUES = {"true", "false", "yes", "no", "on", "off", "none", "null"}


def _plain(v):
    return v.lower() not in COMMON_VALUES and re.fullmatch(r"[0-9.+-]+", v) is None


def _env_secret(v):
    return len(v) >= ENV_MIN and _plain(v)


def _env_secret_substr(v):
    return len(v) >= ENV_MIN_SUBSTR and _plain(v)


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
    text = INTERP.sub(_interp, text)
    text = NAMEVAL.sub(_nameval, text)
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
    text = DOTTED.sub(_dotted, text)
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
    full = None
    if len(data) > cap:
        full = data
        try:
            fcap = int(os.environ.get("KEEPCELL_FULL_CAP", "") or FULLCAP)
        except ValueError:
            fcap = FULLCAP
        if len(full) > fcap:
            fmarker = ("\n[truncated at %d bytes]\n" % fcap).encode()
            full = full[:max(fcap - len(fmarker), 0)].decode("utf-8", "ignore").encode("utf-8") + fmarker
            print("keepcell: full copy of %s hit the %d byte hard cap (marker written)" % (os.path.basename(dest), fcap), file=sys.stderr)
        marker = ("\n[truncated at %d bytes]\n" % cap).encode()
        data = data[:max(cap - len(marker), 0)].decode("utf-8", "ignore").encode("utf-8") + marker
    try:
        d = os.path.dirname(os.path.abspath(dest))
        made = [x for x in (os.path.dirname(d), d) if not os.path.isdir(x)]
        os.makedirs(d, exist_ok=True)
        for x in made:
            os.chmod(x, 0o700)   # a dir WE created: owner only, whatever the umask (an existing results dir is left as it is)
        if full is not None:
            gfd = os.open(dest + ".gz", os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
            with os.fdopen(gfd, "wb") as gf:
                os.fchmod(gf.fileno(), 0o600)
                with gzip.GzipFile(fileobj=gf, mode="wb", mtime=0) as z:
                    z.write(full)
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
