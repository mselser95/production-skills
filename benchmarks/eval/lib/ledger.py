#!/usr/bin/env python3
"""ledger.py -- ONE cumulative spend ledger per preregistration (p385), so a new --out file cannot reset what a prereg has spent.

  ledger.py path    <prereg.yaml>                       -> the ledger path: <state dir>/<sha256 of the prereg's BYTES>.spend.jsonl (marker .spend.started, lock .spend.lock);
                                                          exit 2 if the state dir, ledger, marker or lock is a symlink, or the state dir is on a network filesystem.
  ledger.py watermark <ledger>                          -> raises this prereg's row of benchmarks/eval/spend-watermarks.tsv (sha256<TAB>usd<TAB>date, tracked in git) to prior; never lowers it
  ledger.py lock    <ledger>                            -> takes the EXCLUSIVE lock on inherited fd 9 (the caller did `exec 9>>lockfile`); exit 2 if another run holds it. Held until the caller exits.
  ledger.py prior   <ledger> [fallback-cap]             -> USD already spent under this prereg (4 decimals); exit 2 if the ledger is tampered/unreadable
  ledger.py begin   <ledger> <out> <start-spent> <p90-est> <run-cap>   -> records a run start (needs the lock held), prints its TOKEN
  ledger.py end     <ledger> <token> <start-spent> <final-spent>       -> records the run's delta (final - start, never negative)
  ledger.py verify  <ledger> <token>                    -> exit 0 only for a begun, not-yet-ended run whose lock is HELD by a live process
  ledger.py single  <ledger> <task> <max-budget-usd>    -> records an EVAL_UNBUDGETED_SINGLE_CELL cell, counted at its max_budget_usd (refused while a run holds the lock)

prior = sum of ended runs' deltas + (a run that began but never ended, e.g. a crash: its run CAP, never the estimate) + each single cell's cap
+ a torn LAST line (a crashed write: counted at the largest cap seen, else the fallback cap, with a warning; the next append replaces it by a
`crash` record). Invalid JSON anywhere but the last line is a refusal. A missing ledger means 0 ONLY for the first run of a prereg: the first
record also writes the marker (AFTER the ledger line), and a missing ledger with a marker present is a deleted ledger -> exit 2 (fail closed).
Both files deleted together is not detectable here (the state dir is gitignored: a deletion of the whole state dir is an operator act, not a git diff). Runs of one prereg are serialised
by the lock: a second concurrent run is refused, not queued.

KEY = THE PREREG'S CONTENT, NOT ITS PATH (validator NO-OK 2026-12-20). The ledger and lock are named by sha256(prereg bytes) and live in ONE central state dir
(benchmarks/eval/.spend, or $EVAL_SPEND_DIR), independent of where the prereg sits: `Pre.yaml` / `pre.yaml` on a case-insensitive filesystem, a symlink, a
HARD LINK and a COPY of one prereg all map to ONE ledger and ONE lock, so none of them resets the cumulative cap. Consequence, by design: EDITING a prereg's
bytes starts a NEW ledger at 0. That is a governed, visible change, not a loophole: a preregistration is frozen once written -- lib/prereg.py binds the run
(hypothesis, contrast, arms, tasks, n, grader sha256s) to the file and refuses a run it does not cover, and the file sits in git, so an edit to reset spend
shows in the diff and in review (README "Preregistration (rule 3)"). The state dir must be a plain directory (never a symlink; its ledger, marker and lock
neither).

LOCAL DISK ONLY: flock(2) is NOT exclusive on NFS and on other filesystems without flock (it can silently succeed for two hosts), so the lock would not serialise
runs. `path` refuses (exit 2) when the state dir sits on a filesystem it can detect as a network one (parsed from `mount`: nfs, smbfs, cifs, afpfs, webdav, 9p,
sshfs, ceph, gluster, lustre ...). Where `mount` is missing or its output cannot be parsed the filesystem is UNDETECTABLE: the check is skipped and the
rule stays documentation -- keep the state dir on a local disk.

CHILDREN MUST NOT HOLD THE LOCK: the lock lives as long as ANY process holds a copy of fd 9. run.sh / ext-ab.sh start every child with `9>&-`, so an orphaned
grandchild of a crashed run cannot keep that run's token valid (verify = the lock is held by a LIVE run process).
"""
import errno
import hashlib
import re
import subprocess
import fcntl
import glob
import json
import math
import os
import sys
import time


sys.dont_write_bytecode = True


class Bad(Exception):
    pass


def paths(ledger):
    base = ledger[:-len(".jsonl")] if ledger.endswith(".jsonl") else ledger
    return ledger, base + ".started", base + ".lock"


NETFS = ("nfs", "nfs3", "nfs4", "smbfs", "smb", "smb2", "smb3", "cifs", "afpfs", "afp", "webdav", "9p", "ceph", "glusterfs", "lustre", "ncpfs", "davfs", "davfs2")


def netfs(fstype):
    t = fstype.lower()
    return t in NETFS or t.startswith("fuse.sshfs") or t.startswith("nfs") or t.startswith("fuse.glusterfs") or t.startswith("fuse.ceph")


def fstype_of(d):
    """The filesystem type of directory d from `mount` (macOS and Linux spellings), or None when it cannot be detected."""
    try:
        out = subprocess.run(["mount"], capture_output=True, text=True, timeout=15, stdin=subprocess.DEVNULL).stdout
    except (OSError, subprocess.SubprocessError):
        return None
    real, best = os.path.realpath(d), None
    for line in out.splitlines():
        m = re.match(r"^.*? on (.+?) (?:type (\S+) )?\((.*)\)\s*$", line)
        if not m:
            continue
        mp = m.group(1)
        if real == mp or real.startswith(mp.rstrip("/") + "/"):
            if best is None or len(mp) >= len(best[0]):
                best = (mp, m.group(2) or m.group(3).split(",")[0].strip())
    return best[1] if best else None


def default_dir():
    return os.path.normpath(os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".spend")))


def same_dir(a, b):
    return os.path.realpath(a) == os.path.realpath(b)


def state_dir():
    dd = default_dir()
    d = os.environ.get("EVAL_SPEND_DIR") or dd
    d = os.path.normpath(os.path.abspath(d))
    if not same_dir(d, dd) and os.environ.get("EVAL_SPEND_DIR_OVERRIDE") != "1":
        raise Bad("EVAL_SPEND_DIR=%s is not the default state dir %s: refused (a fresh dir would reset what a preregistration has spent); "
                  "set EVAL_SPEND_DIR_OVERRIDE=1 to acknowledge (the default dir's spend is added to the new dir's, never replaced)" % (d, dd))
    if os.path.islink(d):
        raise Bad("the spend state dir %s is a symlink: refused" % d)
    if not os.path.isdir(d):
        os.makedirs(d, mode=0o755, exist_ok=True)
    if os.path.islink(d) or not os.path.isdir(d):
        raise Bad("the spend state dir %s is not a plain directory: refused" % d)
    t = fstype_of(d)
    if t and netfs(t):
        raise Bad("the spend state dir %s is on a network filesystem (%s): flock is not exclusive there, so the lock would not serialise runs; use a local disk" % (d, t))
    return d


def ledger_for(prereg):
    try:
        with open(prereg, "rb") as f:
            digest = hashlib.sha256(f.read()).hexdigest()
    except OSError as ex:
        raise Bad("cannot read the preregistration %s: %s" % (prereg, ex))
    d = state_dir()
    lg = os.path.join(d, digest + ".spend.jsonl")
    if not same_dir(d, default_dir()):
        dl = os.path.join(default_dir(), digest + ".spend.jsonl")
        print("ledger: WARNING EVAL_SPEND_DIR_OVERRIDE=1: state dir %s instead of the default %s; the default dir's prior spend for this prereg is USD %.4f "
              "and is ADDED to this dir's; the watermark (spend-watermarks.tsv) still applies. Commit the watermark with the run's results." % (d, default_dir(), prior_plain(dl)), file=sys.stderr)
    return lg


WM_NAME = "spend-watermarks.tsv"
WM_HEADER = ["# sha256 of a preregistration's bytes TAB highest cumulative USD ever recorded locally for it TAB date. Written by ext-ab.sh (lib/ledger.py watermark);",
             "# COMMIT it with the run's results: the gate uses max(ledger prior, this row), so an empty or other state dir cannot reset a prereg's spend."]


def wm_path():
    return os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", WM_NAME)


def digest_of(ledger):
    h = os.path.basename(ledger).split(".")[0]
    if not re.fullmatch(r"[0-9a-f]{64}", h):
        raise Bad("the ledger name %s is not <sha256>.spend.jsonl" % ledger)
    return h


def wm_read():
    rows = {}
    if os.path.islink(wm_path()):
        raise Bad("%s is a symlink: refused (the tracked watermark table must be a plain file)" % WM_NAME)
    try:
        fd = os.open(wm_path(), os.O_RDONLY | os.O_NOFOLLOW)   # no check-then-open window: a link swapped in after the islink check is refused here
    except FileNotFoundError:
        return rows
    except OSError as e:
        if e.errno == errno.ELOOP:
            raise Bad("%s is a symlink: refused (the tracked watermark table must be a plain file)" % WM_NAME)
        raise
    with os.fdopen(fd, "rb") as f:
        raw = f.read().decode("utf-8")
    for n, line in enumerate(raw.splitlines(), 1):
        if not line.strip() or line.startswith("#"):
            continue
        f = line.split("\t")
        if len(f) != 3 or not re.fullmatch(r"[0-9a-f]{64}", f[0]) or not re.fullmatch(r"[0-9]+(\.[0-9]+)?", f[1]) or not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", f[2]):
            raise Bad("%s line %d is malformed (want sha256<TAB>usd<TAB>date): fail closed" % (WM_NAME, n))
        rows[f[0]] = (max(rows.get(f[0], (0.0, ""))[0], float(f[1])), f[2])
    return rows


def wm_prior(ledger):
    return wm_read().get(digest_of(ledger), (0.0, ""))[0]


def wm_write(ledger, usd):
    """Raise this prereg's row to usd (never lower it); sorted, atomic (temp + rename), under a lock on the directory."""
    p = os.path.normpath(wm_path())
    dfd = os.open(os.path.dirname(p), os.O_RDONLY)
    try:
        fcntl.flock(dfd, fcntl.LOCK_EX)
        rows = wm_read()
        h = digest_of(ledger)
        old = rows.get(h, (0.0, ""))
        usd = math.ceil(usd * 10000 - 1e-9) / 10000.0   # round UP at 4 decimals: the stored mark is never below the real spend
        if usd > old[0] or h not in rows:
            rows[h] = (max(usd, old[0]), time.strftime("%Y-%m-%d", time.gmtime()))
        out = "".join(l + "\n" for l in WM_HEADER) + "".join("%s\t%.4f\t%s\n" % (k, v[0], v[1]) for k, v in sorted(rows.items()))
        for stale in glob.glob(glob.escape(p) + ".tmp.*"):   # a crashed run's temp file (we hold the lock): never read, removed so it cannot linger in the tracked dir
            if not re.fullmatch(r"\.tmp\.[0-9]+", stale[len(p):]):   # only the writer's own <path>.tmp.<pid> form: a user's spend-watermarks.tsv.tmp.notes is never ours to delete
                continue
            try:
                os.unlink(stale)
            except OSError:
                pass
        tmpf = "%s.tmp.%d" % (p, os.getpid())
        with open(tmpf, "w") as f:
            f.write(out)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmpf, p)
    finally:
        os.close(dfd)


def nosym(ledger):
    if os.path.islink(os.path.dirname(ledger) or "."):
        raise Bad("%s is a symlink: refused (the spend state dir must be a plain directory)" % os.path.dirname(ledger))
    for p in paths(ledger):
        if os.path.islink(p):
            raise Bad("%s is a symlink: refused (the ledger, its marker and its lock must be plain files)" % p)


def records(ledger, fallback=0.0):
    """-> (recs, torn_cap or None). torn_cap is set when the LAST line was torn (counted at that cap)."""
    nosym(ledger)
    lg, sent, _ = paths(ledger)
    if not os.path.exists(lg):
        if os.path.exists(sent):
            raise Bad("the spend ledger %s is missing but its run-start marker %s exists: a deleted ledger (fail closed)" % (lg, sent))
        return [], None
    with open(lg, "rb") as f:
        raw = f.read()
    lines = raw.split(b"\n")
    clean_end = raw.endswith(b"\n") or raw == b""
    if lines and lines[-1] == b"":
        lines.pop()
    recs, torn = [], False
    for n, line in enumerate(lines, 1):
        last = n == len(lines)
        if not line.strip():
            continue
        try:
            r = json.loads(line.decode("utf-8"))
            if not isinstance(r, dict) or r.get("t") not in ("run", "end", "single", "crash"):
                raise ValueError("not a ledger record")
            if last and not clean_end:
                raise ValueError("no trailing newline")
        except ValueError:
            if last:
                torn = True
                break
            raise Bad("%s line %d is not a ledger record" % (lg, n))
        recs.append(r)
    if raw == b"":
        torn = True
    if not recs and not torn:
        raise Bad("the spend ledger %s is empty" % lg)
    tc = None
    if torn:
        caps = [r["cap"] for r in recs if isinstance(r.get("cap"), (int, float)) and not isinstance(r.get("cap"), bool) and math.isfinite(r["cap"]) and r["cap"] >= 0]
        tc = max(caps + [float(fallback)])
        print("ledger: WARNING the last line of %s is torn (a crashed write): counted as a crashed run at USD %.2f" % (lg, tc), file=sys.stderr)
    return recs, tc


# ascii_num: byte-identical to prereg.ascii_num and spent.ascii_num (eval-cost-selftest compares them); a copy, because the suite runs these files stand-alone
def ascii_num(s, what, integer=False):
    """THE one parser of a numeric CLI/user value: ASCII digits only ([0-9]+ or [0-9]+.[0-9]+), so no sign, no whitespace, no inf/nan/exponent and no
    non-ASCII digits (Python's int()/float() accept Arabic-Indic digits). Every field is non-negative (a USD amount or a count). Raises ValueError."""
    if not isinstance(s, str) or not re.fullmatch(r"[0-9]+" if integer else r"[0-9]+(\.[0-9]+)?", s, re.ASCII):   # ASCII-GATE
        raise ValueError("%s must be a plain ASCII %s, got %r" % (what, "non-negative integer" if integer else "non-negative number (digits, optional .digits)", s))
    v = int(s) if integer else float(s)
    if not math.isfinite(v):
        raise ValueError("%s is not finite: %r" % (what, s))
    return v


def num(x, what):
    if isinstance(x, bool) or not isinstance(x, (int, float)) or not math.isfinite(x) or x < 0:
        raise Bad("%s is not a finite number >= 0: %r" % (what, x))
    return float(x)


def prior(ledger, fallback=0.0):
    """USD already spent: max(this ledger + the DEFAULT dir's ledger of the same prereg when the state dir was overridden, the tracked watermark)."""
    total = prior_plain(ledger, fallback)
    if not same_dir(os.path.dirname(os.path.abspath(ledger)), default_dir()):
        total += prior_plain(os.path.join(default_dir(), os.path.basename(ledger)), fallback)
    return max(total, wm_prior(ledger))


def prior_plain(ledger, fallback=0.0):
    recs, tc = records(ledger, fallback)
    ended = {r.get("id") for r in recs if r["t"] == "end"}
    total = tc or 0.0
    for r in recs:
        if r["t"] == "end":
            total += num(r.get("delta"), "end.delta")
        elif r["t"] == "run" and r.get("id") not in ended:
            total += num(r.get("cap"), "run.cap")   # a run that never ended counts at its CAP, never at its estimate
        elif r["t"] in ("single", "crash"):
            total += num(r.get("cap"), r["t"] + ".cap")
    return total


def lock_held_elsewhere(ledger):
    """True when a live process holds the lock (a fresh open file description conflicts even inside our own process tree)."""
    lk = paths(ledger)[2]
    try:
        fd = os.open(lk, os.O_RDWR | os.O_NOFOLLOW)
    except OSError:
        return False
    try:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            return True
        return False
    finally:
        os.close(fd)


def take_lock(ledger):
    nosym(ledger)
    lk = paths(ledger)[2]
    try:
        st, fs = os.lstat(lk), os.fstat(9)
    except OSError:
        raise Bad("no lock file %s open on fd 9" % lk)
    if (st.st_ino, st.st_dev) != (fs.st_ino, fs.st_dev):
        raise Bad("fd 9 is not the lock file %s" % lk)
    try:
        fcntl.flock(9, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        raise Bad("another run of this preregistration holds the spend lock %s: refused (not queued)" % lk)


def append(ledger, rec, fallback, need_lock=True):
    if need_lock and not lock_held_elsewhere(ledger):
        raise Bad("the spend lock %s is not held: a record is written only under the lock" % paths(ledger)[2])
    recs, tc = records(ledger, fallback)   # refuses a tampered / deleted ledger before anything is added
    lg, sent, _ = paths(ledger)
    if tc is not None:   # replace the torn tail by a valid crash record, so the ledger stays appendable
        raw = open(lg, "rb").read()
        cut = raw.rfind(b"\n") + 1
        fd = os.open(lg, os.O_WRONLY | os.O_NOFOLLOW)
        os.ftruncate(fd, cut); os.close(fd)
        wr(lg, {"t": "crash", "cap": tc, "ts": now()})
    rec["ts"] = now()
    wr(lg, rec)   # the ledger line FIRST, the marker after: a crash between them leaves a ledger without a marker, never a marker without a ledger
    if not os.path.exists(sent):
        fd = os.open(sent, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o644)
        os.write(fd, ("%s\n" % now()).encode()); os.close(fd)


def now():
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def wr(lg, rec):
    fd = os.open(lg, os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW, 0o644)
    try:
        os.write(fd, (json.dumps(rec, sort_keys=True) + "\n").encode())   # one write() of the whole line
        os.fsync(fd)
    finally:
        os.close(fd)


def main(a):
    if len(a) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    cmd, lg = a[1], a[2]
    try:
        if cmd == "path":
            real = ledger_for(lg)
            nosym(real)
            print(real); return 0
        if cmd == "lock" and len(a) == 3:
            take_lock(lg); return 0
        if cmd == "prior" and len(a) in (3, 4):
            print("%.4f" % prior(lg, num(ascii_num(a[3], "fallback-cap"), "fallback-cap") if len(a) == 4 else 0.0)); return 0
        if cmd == "watermark" and len(a) == 3:
            wm_write(lg, prior(lg)); return 0
        if cmd == "begin" and len(a) == 7:
            tok = "%d-%d" % (int(time.time() * 1000), os.getpid())
            cap = num(ascii_num(a[6], "run-cap"), "run-cap")
            append(lg, {"t": "run", "id": tok, "out": a[3], "start": num(ascii_num(a[4], "start-spent"), "start-spent"), "est": num(ascii_num(a[5], "p90-est"), "p90-est"), "cap": cap}, cap)
            print(tok); return 0
        if cmd == "end" and len(a) == 6:
            append(lg, {"t": "end", "id": a[3], "delta": max(0.0, num(ascii_num(a[5], "final-spent"), "final-spent") - num(ascii_num(a[4], "start-spent"), "start-spent"))}, 0.0); return 0
        if cmd == "verify" and len(a) == 4:
            recs, _ = records(lg)
            began = any(r["t"] == "run" and r.get("id") == a[3] for r in recs)
            ended = any(r["t"] == "end" and r.get("id") == a[3] for r in recs)
            return 0 if began and not ended and lock_held_elsewhere(lg) else 2   # an unended run whose lock is free is a crashed run: its token is dead
        if cmd == "single" and len(a) == 5:
            cap = num(ascii_num(a[4], "max-budget-usd"), "max-budget-usd")
            lk = paths(lg)[2]
            nosym(lg)
            fd = os.open(lk, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o644)
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError:
                raise Bad("a run of this preregistration holds the spend lock %s: refused" % lk)
            append(lg, {"t": "single", "task": a[3], "cap": cap}, cap, need_lock=False)
            os.close(fd); return 0
    except (Bad, ValueError, OSError) as ex:
        print("ledger: REFUSED -- %s" % ex, file=sys.stderr); return 2
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
