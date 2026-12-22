#!/usr/bin/env python3
"""seatbelt.py <workdir> <home> <gocache> <tmpdir> <read-only|workspace-write>
              [--deny-root P]... [--allow-read P]... [--deny-read P]... [--reallow-read P]... [--protect P]... [--readonly-file P]... [--allow-managed-prefs] [--no-network]   -> sandbox-exec profile on stdout

WHY. Claude Code has no OS sandbox of its own here (Codex does). A tool
allowlist is a prefix match: `go test -exec <prog>`, `go build -o /anywhere`,
`git diff --output=/path` run or write outside the workdir. This profile is the
actual control. The agent has unrestricted Bash and an open network, so anything
it can READ it can send out: a list of secret paths to deny is never complete
(other clones of the repo, the git object store with the hidden grader, shell
history, other tools' config dirs, the profile file itself ...). So user data is
DEFAULT-DENY and the cell re-allows only what it needs.

Profile, in this order (Seatbelt uses the LAST matching rule):
  1. (allow default); every file WRITE denied except /dev/null /dev/tty /dev/dtracehelper.
  2. file-read* AND file-write* denied on the DENIED ROOTS: /Users /Volumes /tmp /private/tmp
     /var/folders /private/var/folders (`--deny-root P` repeated REPLACES this list: tests use a
     fake tree), and on /var/run + /private/var/run (sockets: docker, agents) always, plus every
     path ending in docker.sock. Unix-socket connect is denied under the denied roots too.
  3. re-allowed, by real path: READ+WRITE on home, GOCACHE, TMPDIR; READ on the workdir (WRITE
     only in workspace-write); READ on each `--allow-read P` that lies under a denied root (the
     CLI's install root, the Go toolchain, git's exec path); unix-socket connect inside the
     three RW dirs.
  4. `--deny-read P` (the repo, the task dir, auth dirs): denied again AFTER the re-allows, and a
     docker.sock / agent socket rule last of all.
  4b. file-read-metadata (stat only), as LITERALS, on each ancestor dir of the re-allowed cell paths that
     lies under a denied root (CLIs canonicalise their home); no data, no listing, no siblings.
  5. `--reallow-read P` (a CLI whose install dir lies INSIDE a `--deny-read` dir, e.g. the real
     ~/.codex/packages/...): READ re-allowed AFTER the denies, for that one dir only; siblings and
     parents stay denied. Refused (exit 2) if P is, or contains, a `--protect` path or a
     `--deny-read` path, or if it is at or above a denied root.
  6. `--readonly-file P` (a staged credential inside the RW home): `(deny file-write* (literal P))` last of
     all, so the file stays READABLE but cannot be written, truncated, unlinked, renamed over, replaced by a
     symlink or created anew under that name (proved by selftest 14v3). P is taken as dirname-realpath + basename.
  7. `--allow-managed-prefs` (no value; passed by the Codex host ONLY): ONE extra delimited block after the IPC block,
     see MANAGED_PREFS_BLOCK. Without the flag the profile is byte-identical to what it was before the flag existed.
Fail closed (exit 2): a re-allowed path that IS or CONTAINS a denied root, a `--deny-read` path or a
`--protect` path (the profile's own dir): the re-allow would re-open what is denied. Paths are
resolved with realpath (/var -> /private/var) because seatbelt matches the resolved path. No
environment variable is read here. TCP is NOT filtered (the CLI must reach its API).
"""
import os
import sys

sys.dont_write_bytecode = True

DEFAULT_ROOTS = ("/Users", "/Volumes", "/private/tmp", "/tmp", "/private/var/folders", "/var/folders")
RUNTIME_DENY = ("/private/var/run", "/var/run")
SOCK_RE = r'(docker\.sock|agent[^/]*\.sock|S\.gpg-agent[^/]*|S\.ssh-agent[^/]*|/Listeners)$'
USAGE = ("usage: seatbelt.py <workdir> <home> <gocache> <tmpdir> <read-only|workspace-write> "
         "[--deny-root P]... [--allow-read P]... [--deny-read P]... [--reallow-read P]... [--protect P]... [--readonly-file P]... [--allow-managed-prefs] [--no-network]")

# ONE delimited block, emitted last. `(allow default)` leaves every kernel/IPC channel open that does not touch a file path,
# and those persist or act OUTSIDE the cell (a shared-memory name holding the staged credential outlives the cell; a
# `kill -9` of the harness's holder process disables the credential wipe). Each rule below was shown OPEN by a probe before it was
# added (selftest section 24); channels that were already closed (unix sockets and xattr outside the cell, launchd `submit`,
# `defaults write` into the real user domain) have a case and no rule. Operation names are those macOS 27.2 accepts: an unknown
# name makes sandbox-exec reject the whole profile, which the adapters turn into exit 79 (they run `sandbox-exec -f P /usr/bin/true` first).
IPC_BLOCK = [
    ";; BEGIN ipc-and-signal denies (seatbelt.py IPC_BLOCK)",
    "(deny ipc-posix-shm*)",                      # POSIX shm: a named segment would outlive the cell and carry data out
    "(deny ipc-posix-sem*)",                      # POSIX named semaphores: same, a name outside the cell
    "(deny ipc-sysv-shm)",                        # SysV shared memory: a segment outlives the cell
    "(deny ipc-sysv-sem)",                        # SysV semaphores
    "(deny ipc-sysv-msg)",                        # SysV message queues
    "(deny signal)",                              # no signal to any process ...
    "(allow signal (target same-sandbox))",       # ... except the cell's own (itself and its children): the holder and the harness are outside
    '(deny mach-lookup (global-name "com.apple.pasteboard.1") (global-name "com.apple.pboard"))',    # the user's pasteboard (pbcopy)
    ";; END ipc-and-signal denies",
]

# Codex >= 0.157 calls CFPreferencesAppSynchronize("com.openai.codex") at start (loader source read for 0.157 to 0.172, file
# codex-rs/config/src/loader/macos.rs) and exits with "Failed to synchronize managed preferences" when it returns 0; there is no
# documented switch. Measured on macOS 27.2: the denied operation is `ipc-posix-shm-read-data` on cfprefsd's shared-memory pages
# (names apple.cfprefs.daemonv1 and apple.cfprefs.<uid>v1), blocked by the `(deny ipc-posix-shm*)` of IPC_BLOCK; mach lookups were
# never the problem. Only with --allow-managed-prefs, emitted after IPC_BLOCK. Precedence, measured: a rule on the SPECIFIC operation
# (ipc-posix-shm-read-data) beats the `(deny ipc-posix-shm*)` parent wherever it sits (the allow placed BEFORE the deny works too), so
# the position is for readers, not for effect; selftest 24l proves the behaviour and 24p/24q that the allow stays read-data and two names.
# Measured: the profile language cannot scope preference reads by domain (`user-preference-read` with `preference-domain` loads and
# changes nothing; a file-read deny on /Library/Managed Preferences does not stop cfprefsd either).
# EXPOSED with the flag: forced (administrator-managed) values of ANY domain, and the global and system domains through the
# preferences API (without the flag that API returns defaults; the same values were already readable as FILES under /Library), and
# the counters of the per-user page, which change when any application writes a preference (an observable signal, read-only).
# STILL BLOCKED: per-user domains (the /Users file deny reaches cfprefsd, measured) and every preference write.
MANAGED_PREFS_BLOCK = [
    ";; BEGIN managed-prefs (seatbelt.py MANAGED_PREFS_BLOCK, --allow-managed-prefs)",
    # READ-DATA only on exactly cfprefsd's two pages: no shm create/write, no apple.shm.notification_center (not needed: sync returns 1 without it)
    '(allow ipc-posix-shm-read-data (ipc-posix-name-regex #"^apple\\.cfprefs\\.(daemon|[0-9]+)v1$"))',
    # writes to user defaults are persistence outside the cell: denied by name, on top of the file-write deny on ~/Library/Preferences
    # (the explicit rule is the one that decides when the user's home is not a denied root; selftest 24o)
    "(deny user-preference-write)",
    ";; END managed-prefs",
]


# --no-network (the GRADER sandbox only): the step that runs the agent's code gets no network of its own, as on Linux (seccomp + Landlock).
# What is blocked, exactly (selftest 28m, 28p, 28q, 28r, each proven RED against its own mutation):
#   1. ONE `(deny network*)`: outbound, inbound and bind, TCP, UDP and raw, loopback, unix sockets too (stricter than Linux, which keeps AF_UNIX).
#   2. DELEGATION: a step that cannot open a socket could still ask a system service to do it. mach-lookup is DEFAULT-DENY with an
#      allowlist of MACH_ALLOW (below), so mDNSResponder (DNS), launchservices, the Apple-event services and every other daemon are
#      unreachable. `(deny lsopen)` and a deny of process-exec for /usr/bin/open and /usr/bin/osascript close the two front doors to
#      them by name (a belt over the lookup deny).
# NOT blocked (stated, not hidden): `(deny appleevent-send)` was measured to have no effect on this macOS (README, "IPC and signal denies"), so
# the lookup deny is what stops an Apple event; a process-exec deny is by path, so a COPY of osascript is not stopped by that rule alone (the
# copy is still stopped by the lookup deny). The grader selftests (grade_impl, grade_ticket, grade_synth, grade_ops) pass with it, so no grader
# step needs the network or more services than MACH_ALLOW; a step that did would fail, never be opened up for.
# Emitted LAST (Seatbelt uses the LAST matching rule), the allow after the deny.
MACH_ALLOW = []   # global-name of each service the confined step really needs; found from deny-all by adding only what a selftest needed
NONET_BLOCK = [
    ";; BEGIN no-network (seatbelt.py NONET_BLOCK, --no-network)",
    "(deny network*)",
    "(deny lsopen)",
    '(deny process-exec (literal "/usr/bin/open") (literal "/usr/bin/osascript"))',
    "(deny mach-lookup)",
] + ['(allow mach-lookup (global-name "%s"))' % n for n in MACH_ALLOW] + [
    ";; END no-network",
]


def bad(p):
    return '"' in p or "\\" in p or "\n" in p


def within(p, root):
    return p == root or p.startswith(root.rstrip("/") + "/")


def forms(p):
    """the path as given (absolute) and its real path: seatbelt matches the real one, humans give the other"""
    a = os.path.abspath(p)
    return sorted({a, os.path.realpath(p)})


def main():
    if len(sys.argv) < 6 or sys.argv[5] not in ("read-only", "workspace-write"):
        print(USAGE, file=sys.stderr)
        return 2
    workdir, home, gocache, tmpdir, mode = sys.argv[1:6]
    rest = sys.argv[6:]
    roots, allow_read, deny_read, protect, reallow, rofiles = [], [], [], [], [], []
    managed = False
    nonet = False
    i = 0
    while i < len(rest):
        flag = rest[i]
        if flag == "--no-network":   # no value: the grader sandbox (lib/grader_sandbox.py) passes it; the agent cells never do (they need their API)
            nonet = True
            i += 1
            continue
        if flag == "--allow-managed-prefs":   # the only option without a value
            managed = True
            i += 1
            continue
        if i + 1 >= len(rest):
            print("seatbelt.py: option without a value", file=sys.stderr)
            return 2
        val = rest[i + 1]
        i += 2
        if flag == "--deny-root":
            roots.append(val)
        elif flag == "--allow-read":
            allow_read.append(val)
        elif flag == "--deny-read":
            deny_read.append(val)
        elif flag == "--reallow-read":
            reallow.append(val)
        elif flag == "--protect":
            protect.append(val)
        elif flag == "--readonly-file":
            rofiles.append(val)
        else:
            print("seatbelt.py: unknown option %s" % flag, file=sys.stderr)
            return 2
    roots = roots or list(DEFAULT_ROOTS)
    droots = sorted({f for r in roots for f in forms(r)})
    runtime = sorted({f for r in RUNTIME_DENY for f in forms(r)})
    extras = sorted({f for r in deny_read for f in forms(r)})
    prot = sorted({f for r in protect for f in forms(r)})
    for p in droots + runtime + extras + prot + [workdir, home, gocache, tmpdir] + allow_read + reallow + rofiles:
        if bad(p) or bad(os.path.realpath(p)):
            print("seatbelt.py: refusing a path with a quote/backslash/newline: %r" % p, file=sys.stderr)
            return 2

    rw = [home, gocache, tmpdir] + ([workdir] if mode == "workspace-write" else [])
    for p in [home, gocache, tmpdir, workdir]:
        os.makedirs(p, exist_ok=True)
    ro = [workdir]
    for p in allow_read:   # emitted only when something denies it; otherwise the re-allow is noise
        r = os.path.realpath(p)
        if any(within(r, d) for d in droots):
            ro.append(p)
    # fail closed: nothing re-allowed may be, or contain, something that stays denied
    guarded = [("denied root", d) for d in droots + runtime] + [("denied path", d) for d in extras] + [("protected path", d) for d in prot]
    for p in set(rw + ro + [workdir, home, gocache, tmpdir]):
        r = os.path.realpath(p)
        for what, d in guarded:
            if within(d, r) or (within(r, d) and what != "denied root"):
                print("seatbelt.py: %s lies %s %s %s; refusing to re-allow it" % (
                    r, "at or above" if within(d, r) else "under", what, d), file=sys.stderr)
                return 2

    # a --reallow-read dir may sit UNDER a denied path (that is its purpose) but must not equal or contain
    # anything that stays denied, nor be at or above a denied root
    for p in reallow:
        r = os.path.realpath(p)
        for what, d in [("denied root", d) for d in droots + runtime] + [("denied path", d) for d in extras] + [("protected path", d) for d in prot]:
            if within(d, r) or (within(r, d) and what == "protected path"):
                print("seatbelt.py: %s lies %s %s %s; refusing to re-allow it" % (
                    r, "at or above" if within(d, r) else "under", what, d), file=sys.stderr)
                return 2

    def subs(paths):
        return " ".join('(subpath "%s")' % os.path.realpath(p) for p in dict.fromkeys(paths))

    out = ["(version 1)", "(allow default)", "(deny file-write*)",
           '(allow file-write* (literal "/dev/null") (literal "/dev/tty") (literal "/dev/dtracehelper"))']
    out.append("(deny file-read* file-write* %s)" % " ".join('(subpath "%s")' % d for d in droots + runtime))
    # a `remote unix-socket` form takes ONE filter (several are not OR-ed, found by trial): one rule per path
    out += ['(deny network-outbound (remote unix-socket (subpath "%s")))' % d for d in droots]
    out.append("(allow file-read* file-write* %s)" % subs(rw[:3]))
    out += ['(allow network-outbound (remote unix-socket (subpath "%s")))' % os.path.realpath(p) for p in rw[:3]]
    if mode == "workspace-write":
        out.append("(allow file-write* %s)" % subs([workdir]))
    out.append("(allow file-read* %s)" % subs(ro))
    # Some CLIs canonicalise their home (lstat of EVERY ancestor); under a denied root that fails. Allow
    # METADATA ONLY (stat) on the ancestor directories themselves, as literals: no data, no listing, and
    # nothing on their siblings or children. Emitted before the --deny-read rules so those still win.
    anc = []
    for p in [home, gocache, tmpdir, workdir]:
        for f in forms(p):   # the path as given too: a CLI lstat()s the symlinked /tmp or /var itself
            d = os.path.dirname(f)
            while d != os.path.dirname(d):
                if any(within(d, r) for r in droots) and d not in anc:
                    anc.append(d)
                d = os.path.dirname(d)
    if anc:
        out.append("(allow file-read-metadata %s)" % " ".join('(literal "%s")' % d for d in anc))
    for d in extras:
        out.append('(deny file-read* file-write* (subpath "%s"))' % d)
    if reallow:
        out.append("(allow file-read* %s)" % subs(reallow))
        # a re-allowed file under a denied path is reached by CLIs that lstat every ancestor first: METADATA ONLY,
        # literals, on its ancestors (no data, no listing, no siblings). Emitted after the denies so it is effective.
        ranc = []
        for p in reallow:
            for f in forms(p):   # as given too: the CLI lstat()s the symlinked /tmp itself
                d = os.path.dirname(f)
                while d != os.path.dirname(d):
                    if d not in ranc:
                        ranc.append(d)
                    d = os.path.dirname(d)
        out.append("(allow file-read-metadata %s)" % " ".join('(literal "%s")' % d for d in ranc))
    for p in rofiles:   # the entry itself (never resolved through a symlink): read stays allowed, every write to the name is denied
        out.append('(deny file-write* (literal "%s"))' % os.path.join(os.path.realpath(os.path.dirname(os.path.abspath(p))), os.path.basename(p)))
    out.append('(deny file-read* file-write* (regex #"%s"))' % SOCK_RE)
    out.append('(deny network-outbound (remote unix-socket (path-regex #"%s")))' % SOCK_RE)
    out += IPC_BLOCK
    if managed:
        out += MANAGED_PREFS_BLOCK
    if nonet:
        out += NONET_BLOCK
    print("\n".join(out))
    return 0


if __name__ == "__main__":
    sys.exit(main())
