#!/usr/bin/env python3
"""cache-memcached-guards-probe.py - the guarded operations of CLIENT.md on a REAL server (stdlib only).

  cache-memcached-guards-probe.py HOST

Each Conn is one client; two Conns are two clients racing, in the order the script runs them (the
adversarial interleavings are explicit, one line each). Prints `PASS <what>` / `FAIL <what>`; exit 1 on any FAIL.
Run inside a container on the compose network (scripts/cache-memcached-guards-live.sh).
"""
import socket
import sys
import time

fails = 0


def check(ok, what):
    global fails
    print(("PASS " if ok else "FAIL ") + what, flush=True)
    if not ok:
        fails += 1


def eq(got, want, what):
    check(got == want, what if got == want else f"{what} (wanted {want!r}, got {got!r})")


class Conn:
    """One client: a socket and a read buffer."""

    def __init__(self, host):
        self.s = socket.create_connection((host, 11211), 3)
        self.s.settimeout(3)
        self.buf = b""

    def _more(self):
        data = self.s.recv(65536)
        if not data:
            raise ConnectionError("server closed the connection")
        self.buf += data

    def line(self):
        while b"\r\n" not in self.buf:
            self._more()
        out, _, self.buf = self.buf.partition(b"\r\n")
        return out.decode()

    def body(self, n):
        while len(self.buf) < n + 2:
            self._more()
        out, self.buf = self.buf[:n], self.buf[n + 2:]
        return out.decode()

    # classic text protocol
    def store(self, verb, key, val, exp=0, cas=None):
        extra = "" if cas is None else f" {cas}"
        self.s.sendall(f"{verb} {key} 0 {exp} {len(val)}{extra}\r\n{val}\r\n".encode())
        return self.line()

    def gets(self, key):
        self.s.sendall(f"gets {key}\r\n".encode())
        first = self.line()
        if first == "END":
            return None
        parts = first.split()
        val = self.body(int(parts[3]))
        eq(self.line(), "END", "gets reply ends with END")
        return val, int(parts[4])

    def delete(self, key):
        self.s.sendall(f"delete {key}\r\n".encode())
        return self.line()

    # meta protocol
    def mg(self, key, flags):
        self.s.sendall(f"mg {key} {flags}\r\n".encode())
        first = self.line()
        if first.startswith("VA"):
            n = int(first.split()[1])
            return first.split()[2:], self.body(n)
        return first.split(), None

    def ms(self, key, val, flags=""):
        self.s.sendall(f"ms {key} {len(val)} {flags}\r\n{val}\r\n".encode())
        return self.line()

    def md(self, key, flags=""):
        self.s.sendall(f"md {key} {flags}\r\n".encode())
        return self.line()


def flag(flags, letter):
    for f in flags:
        if f[:1] == letter:
            return f[1:]
    return None


def lease_classic(host):
    """cache-aside guarded fill without meta commands: the lease is an item `L:<token>` taken with add."""
    R, S, W = Conn(host), Conn(host), Conn(host)
    # control: no writer in between -> the fill lands
    eq(R.gets("g:a1"), None, "classic aside: reader R misses")
    eq(R.store("add", "g:a1", "L:tokR", 30), "STORED", "classic aside: R takes the lease with add")
    eq(S.store("add", "g:a1", "L:tokS", 30), "NOT_STORED", "classic aside: a second reader's add fails (lease held: it loads and serves, no fill)")
    got = R.gets("g:a1")
    eq(got[0] if got else None, "L:tokR", "classic aside: R sees its own lease item before filling")
    eq(R.store("cas", "g:a1", "V:old", 60, got[1]), "STORED", "classic aside control: no writer -> cas fills")
    eq((R.gets("g:a1") or ("",))[0], "V:old", "classic aside control: the value is cached")
    # the stale-set race: R loaded, the writer committed and deleted, R fills late
    eq(R.store("add", "g:a2", "L:tokR", 30), "STORED", "classic race: R takes the lease")
    stale = R.gets("g:a2")
    eq(W.delete("g:a2"), "DELETED", "classic race: the writer deletes the key (voids the lease)")
    eq(R.store("cas", "g:a2", "V:stale", 60, stale[1]), "NOT_FOUND", "classic race: R's late cas is REFUSED (NOT_FOUND)")
    eq(R.gets("g:a2"), None, "classic race: nothing was cached")
    # the same, but a new reader B took a NEW lease after the delete: R's old cas token must fail too
    eq(R.store("add", "g:a3", "L:tokR", 30), "STORED", "classic race 2: R takes the lease")
    stale = R.gets("g:a3")
    W.delete("g:a3")
    eq(S.store("add", "g:a3", "L:tokS", 30), "STORED", "classic race 2: after the delete B takes a new lease")
    eq(R.store("cas", "g:a3", "V:stale", 60, stale[1]), "EXISTS", "classic race 2: R's cas with the old token is REFUSED (EXISTS)")
    cur = R.gets("g:a3")
    check(cur is not None and cur[0] == "L:tokS" and cur[0] != "L:tokR", "classic race 2: R re-reads, sees B's lease, does not fill")
    # control: the unguarded late set leaves the stale value (the race is real)
    eq(R.store("add", "g:a4", "L:tokR", 30), "STORED", "classic race control: R takes the lease")
    W.delete("g:a4")
    eq(R.store("set", "g:a4", "V:stale", 60), "STORED", "classic race control: an UNGUARDED late set is accepted")
    eq((R.gets("g:a4") or ("",))[0], "V:stale", "classic race control: the stale value is cached (the race is real)")
    # two writers whose invalidations arrive in either order leave the key absent (writers delete, never set)
    W.delete("g:a5")
    eq(W.delete("g:a5"), "NOT_FOUND", "a second delete of an absent key is harmless (NOT_FOUND)")


def lease_meta(host):
    """The same race with meta commands: mg N vivifies and hands out W + a CAS token, md voids, ms C<token> fills."""
    R, S, W = Conn(host), Conn(host), Conn(host)
    fl, _ = R.mg("g:m1", "N30 v c t")
    check("W" in fl and flag(fl, "c") is not None, "meta aside: the first miss wins the fill (W) and gets a CAS token")
    tok = flag(fl, "c")
    fl2, _ = S.mg("g:m1", "N30 v c t")
    check("Z" in fl2 and "W" not in fl2, "meta aside: a second reader is told to wait (Z)")
    eq(R.ms("g:m1", "old", f"C{tok} T60"), "HD", "meta aside control: no writer -> ms with the token fills")
    # the race with a plain delete (md without I removes the item)
    fl, _ = R.mg("g:m2", "N30 v c t")
    tok = flag(fl, "c")
    eq(W.md("g:m2"), "HD", "meta race: the writer md deletes the item")
    got = R.ms("g:m2", "stale", f"C{tok} T60")
    eq(got, "NF", "meta race: R's late ms with the old token is REFUSED (NF: the item was deleted)")
    fl, v = R.mg("g:m2", "v")
    check(v is None or v != "stale", "meta race: the stale value was not cached")
    # the race with an invalidating delete (md I marks stale, keeps the item for stale-while-revalidate)
    fl, _ = R.mg("g:m3", "N30 v c t")
    tok = flag(fl, "c")
    R.ms("g:m3", "v1", f"C{tok} T60")
    fl, _ = R.mg("g:m3", "v c")
    tok_old = flag(fl, "c")
    eq(W.md("g:m3", "I T30"), "HD", "meta race 2: the writer md I marks the item stale")
    got = R.ms("g:m3", "stale", f"C{tok_old} T60")
    eq(got, "EX", "meta race 2: a set carrying the pre-invalidation CAS token is REFUSED (EX)")
    fl, _ = S.mg("g:m3", "v c")
    check("X" in fl and "W" in fl, "meta race 2: the next reader sees the item stale (X) and wins the refill (W)")


def version_guard(host):
    """write-through's version guard: `add` for an absent key, gets + compare + cas for a present one."""
    A, B = Conn(host), Conn(host)
    # absent: both add; the loser re-reads
    eq(A.store("add", "g:v1", "5|x5", 60), "STORED", "version: A creates v5 with add")
    eq(B.store("add", "g:v1", "3|x3", 60), "NOT_STORED", "version: B's add of v3 fails because A created the key meanwhile")
    cur = B.gets("g:v1")
    check(cur is not None and int(cur[0].split("|")[0]) >= 3, "version: B re-reads (gets), sees v5 >= its v3 and does NOT write")
    # present: both read the same token, B writes v7, A's cas of v6 is refused
    a, b = A.gets("g:v1"), B.gets("g:v1")
    eq(B.store("cas", "g:v1", "7|x7", 60, b[1]), "STORED", "version: B's cas of v7 with the token it read lands")
    eq(A.store("cas", "g:v1", "6|x6", 60, a[1]), "EXISTS", "version: A's cas of v6 with the stale token is REFUSED (EXISTS)")
    a = A.gets("g:v1")
    check(int(a[0].split("|")[0]) == 7, "version: A re-reads, sees v7 > its v6 and gives up")
    # tombstone: an entry with a version and no value
    eq(A.store("cas", "g:v1", "9|", 60, a[1]), "STORED", "version: a tombstone v9 (version, empty value) replaces v7")
    t = B.gets("g:v1")
    check(t is not None and t[0] == "9|", "version: a reader sees the tombstone as a miss, with its version")
    eq(B.store("add", "g:v1", "8|late", 60), "NOT_STORED", "version: a late fill of v8 by `add` fails: the tombstone is there")
    check(int(B.gets("g:v1")[0].split("|")[0]) > 8, "version: re-reading shows v9 > v8: the late filler gives up")
    # the documented limit: a delete forgets the version
    A.delete("g:v1")
    eq(B.store("add", "g:v1", "1|old", 60), "STORED", "limit: after a DELETE (or expiry, eviction) an older version is accepted: the TTL is the bound")
    # cas on an absent key never creates it
    eq(A.store("cas", "g:v2", "1|x", 60, 12345), "NOT_FOUND", "cas on a missing key is NOT_FOUND: it cannot create (that is why `add` exists)")


def ttl_rules(host):
    """TTLs are whole seconds; 0 is NEVER expire; above 30 days is an absolute timestamp."""
    C = Conn(host)

    def remaining(key):
        fl, _ = C.mg(key, "t")
        t = flag(fl, "t")
        return None if t is None else int(t)

    eq(C.store("set", "g:t0", "x", 0), "STORED", "ttl: set with exptime 0")
    eq(remaining("g:t0"), -1, "ttl: exptime 0 means NO expiry (never send 0 for a cache entry)")
    eq(C.store("set", "g:t2", "x", 2), "STORED", "ttl: set with exptime 2")
    r = remaining("g:t2")
    check(r in (1, 2), f"ttl: remaining after a 2 s set is {r} seconds")
    eq(C.store("set", "g:t1", "x", 1), "STORED", "ttl: set with exptime 1")
    time.sleep(2.2)
    eq(C.gets("g:t1"), None, "ttl: a 1 s entry is gone after about 2 s")
    eq(C.store("set", "g:t30", "x", 2592000), "STORED", "ttl: 2592000 s (30 days) is still relative")
    r = remaining("g:t30")
    check(r is not None and 2591990 <= r <= 2592000, f"ttl: 30 days is a relative TTL ({r})")
    eq(C.store("set", "g:t31", "x", 2592001), "STORED", "ttl: 2592001 s is accepted")
    eq(C.gets("g:t31"), None, "ttl: above 30 days the number is an ABSOLUTE timestamp (1970): the entry is already expired")
    eq(C.store("set", "g:tneg", "x", -1), "STORED", "ttl: a negative exptime is accepted")
    eq(C.gets("g:tneg"), None, "ttl: a negative exptime expires the entry at once")
    eq(C.store("set", "g:tabs", "x", int(time.time()) + 100), "STORED", "ttl: an absolute future timestamp is accepted")
    r = remaining("g:tabs")
    check(r is not None and 90 <= r <= 105, f"ttl: an absolute timestamp 100 s ahead gives about 100 s ({r})")


def main():
    host = sys.argv[1]
    for fn in (lease_classic, lease_meta, version_guard, ttl_rules):
        try:
            fn(host)
        except (OSError, ConnectionError, TypeError, ValueError, IndexError, AssertionError) as e:  # a probe error is a FAIL line, never a traceback
            check(False, f"{fn.__name__} aborted: {type(e).__name__}: {e}")


main()
sys.exit(1 if fails else 0)
