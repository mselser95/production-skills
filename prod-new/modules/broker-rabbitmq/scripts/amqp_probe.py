#!/usr/bin/env python3
"""amqp_probe.py - a minimal AMQP 0-9-1 client (stdlib only) for scripts/rabbitmq-live.sh.

It exists so the live lane needs no client library pin: it speaks exactly the frames the drills
need (publisher confirms, mandatory returns, basic.get, consume + reject, connection.blocked) and
nothing else. It is a test probe, NOT a client to build services on: use a maintained library.

  python3 -I amqp_probe.py <scenario> --host H --port P --cafile CA --user U --password-file F [...]

Passwords are read from a file, never from argv or the environment. Every scenario prints lines
`PASS <name>` / `FAIL <name>: <why>` / `INFO <text>` and exits 1 on any FAIL.
"""
import argparse, http.client, socket, ssl, struct, sys, time, base64

FRAME_END = b"\xce"


class Closed(Exception):
    def __init__(self, code, text, scope):
        super().__init__("%s closed by broker: %s %s" % (scope, code, text))
        self.code, self.text, self.scope = code, text, scope


def shortstr(s):
    b = s.encode()
    return struct.pack("B", len(b)) + b


def table(d):
    out = b""
    for k, v in d.items():
        out += shortstr(k)
        if isinstance(v, bool):
            out += b"t" + (b"\x01" if v else b"\x00")
        elif isinstance(v, dict):
            out += b"F" + table(v)
        else:
            vb = str(v).encode()
            out += b"S" + struct.pack(">I", len(vb)) + vb
    return struct.pack(">I", len(out)) + out


def read_table(buf, off):
    (size,) = struct.unpack_from(">I", buf, off)
    off += 4
    end = off + size
    res = {}
    while off < end:
        kl = buf[off]
        key = buf[off + 1:off + 1 + kl].decode()
        off += 1 + kl
        t = chr(buf[off])
        off += 1
        if t == "S":
            (n,) = struct.unpack_from(">I", buf, off)
            res[key] = buf[off + 4:off + 4 + n].decode(errors="replace")
            off += 4 + n
        elif t == "s":
            kl = buf[off]
            res[key] = buf[off + 1:off + 1 + kl].decode(errors="replace")
            off += 1 + kl
        elif t == "t":
            res[key] = bool(buf[off])
            off += 1
        elif t in "bB":
            res[key] = buf[off]
            off += 1
        elif t == "I":
            (res[key],) = struct.unpack_from(">i", buf, off)
            off += 4
        elif t in "lT":
            (res[key],) = struct.unpack_from(">q", buf, off)
            off += 8
        elif t == "F":
            res[key], off = read_table(buf, off)
        elif t == "A":
            (n,) = struct.unpack_from(">I", buf, off)
            res[key] = "<array>"
            off += 4 + n
        elif t == "V":
            res[key] = None
        else:
            res[key] = "<type %s>" % t
            break
    return res, end


class Conn:
    def __init__(self, a, user=None, password=None, vhost="app", blocked_capability=True):
        pw = open(a.password_file).read() if password is None else password
        ctx = ssl.create_default_context(cafile=a.cafile)
        ctx.minimum_version = ssl.TLSVersion.TLSv1_2
        raw = socket.create_connection((a.host, a.port), timeout=10)
        self.s = ctx.wrap_socket(raw, server_hostname="localhost")
        self.s.settimeout(10)
        self.buf = b""
        self.blocked = []
        self.s.sendall(b"AMQP\x00\x00\x09\x01")
        self.expect(0, 10, 10)
        props = {"product": "amqp_probe", "capabilities": {"publisher_confirms": True, "connection.blocked": blocked_capability, "consumer_cancel_notify": True}}
        resp = ("\0%s\0%s" % (user or a.user, pw)).encode()
        self.method(0, 10, 11, table(props) + shortstr("PLAIN") + struct.pack(">I", len(resp)) + resp + shortstr("en_US"))
        _, _, args = self.expect(0, 10, 30)
        ch_max, frame_max, _hb = struct.unpack(">HIH", args[:8])
        self.method(0, 10, 31, struct.pack(">HIH", ch_max, frame_max, 0))
        self.method(0, 10, 40, shortstr(vhost) + shortstr("") + b"\x00")
        self.expect(0, 10, 41)
        self.method(1, 20, 10, shortstr(""))
        self.expect(1, 20, 11)

    def close(self):
        try:
            self.s.close()
        except OSError:
            pass

    def method(self, ch, cls, mid, args=b""):
        payload = struct.pack(">HH", cls, mid) + args
        self.s.sendall(struct.pack(">BHI", 1, ch, len(payload)) + payload + FRAME_END)

    def content(self, ch, body, props=b"", flags=0):
        head = struct.pack(">HHQH", 60, 0, len(body), flags) + props
        self.s.sendall(struct.pack(">BHI", 2, ch, len(head)) + head + FRAME_END)
        self.s.sendall(struct.pack(">BHI", 3, ch, len(body)) + body + FRAME_END)

    def read_exact(self, n):
        while len(self.buf) < n:
            chunk = self.s.recv(65536)
            if not chunk:
                raise ConnectionError("connection closed by the broker")
            self.buf += chunk
        out, self.buf = self.buf[:n], self.buf[n:]
        return out

    def frame(self):
        while True:
            t, ch, size = struct.unpack(">BHI", self.read_exact(7))
            payload = self.read_exact(size)
            self.read_exact(1)
            if t == 8:
                continue
            return t, ch, payload

    def next_method(self, timeout=10):
        """Next method frame; handles blocked/unblocked/close notifications on the way."""
        self.s.settimeout(timeout)
        while True:
            t, ch, p = self.frame()
            if t != 1:
                raise ValueError("unexpected frame type %d" % t)
            cls, mid = struct.unpack(">HH", p[:4])
            if (cls, mid) == (10, 60):
                self.blocked.append("blocked")
                continue
            if (cls, mid) == (10, 61):
                self.blocked.append("unblocked")
                continue
            if (cls, mid) in ((20, 40), (10, 50)):
                code = struct.unpack(">H", p[4:6])[0]
                text = p[7:7 + p[6]].decode(errors="replace")
                if (cls, mid) == (20, 40):
                    self.method(ch, 20, 41)
                raise Closed(code, text, "channel" if cls == 20 else "connection")
            return ch, (cls, mid), p[4:]

    def expect(self, ch, cls, mid):
        got_ch, cm, args = self.next_method()
        if cm != (cls, mid):
            raise ValueError("expected %d.%d, got %d.%d" % (cls, mid, cm[0], cm[1]))
        return got_ch, cm, args

    def read_message(self):
        """After a deliver / get-ok / return: header + body frames. Returns (headers, body)."""
        self.s.settimeout(10)
        t, _, p = self.frame()
        if t != 2:
            raise ValueError("expected a content header")
        size, flags = struct.unpack(">QH", p[4:14])
        off, headers = 14, {}
        if flags & 0x8000:
            off += 1 + p[off]
        if flags & 0x4000:
            off += 1 + p[off]
        if flags & 0x2000:
            headers, off = read_table(p, off)
        body = b""
        while len(body) < size:
            t, _, p = self.frame()
            body += p
        return headers, body

    def confirm_select(self):
        self.method(1, 85, 10, b"\x00")
        self.expect(1, 85, 11)

    def publish(self, exchange, key, body, mandatory=True):
        self.method(1, 60, 40, struct.pack(">H", 0) + shortstr(exchange) + shortstr(key) + (b"\x01" if mandatory else b"\x00"))
        self.content(1, body, b"\x02", 0x1000)

    def wait_confirm(self, timeout=10):
        """Returns (acked, returned): returned is True when a basic.return preceded the ack."""
        returned = False
        while True:
            _, cm, args = self.next_method(timeout)
            if cm == (60, 50):
                self.read_message()
                returned = True
            elif cm == (60, 80):
                return True, returned
            elif cm == (60, 120):
                return False, returned

    def get(self, queue):
        self.method(1, 60, 70, struct.pack(">H", 0) + shortstr(queue) + b"\x00")
        _, cm, args = self.next_method()
        if cm == (60, 72):
            return None
        (tag,) = struct.unpack(">Q", args[:8])
        headers, body = self.read_message()
        self.method(1, 60, 80, struct.pack(">QB", tag, 0))
        return headers, body


class Result:
    def __init__(self):
        self.bad = 0

    def ok(self, name):
        print("PASS " + name)

    def no(self, name, why):
        self.bad += 1
        print("FAIL %s: %s" % (name, why))


def open_conn(a, **kw):
    return Conn(a, **kw)


def sc_plain_refused(a, r):
    # no plaintext AMQP listener on 5672, and a plaintext header on the TLS port never gets a Connection.Start
    c = socket.socket()
    c.settimeout(3)
    if c.connect_ex((a.host, 5672)) == 0:
        r.no("plaintext-listener", "5672 accepts connections")
    else:
        r.ok("plaintext-listener: 5672 refused")
    c.close()
    c = socket.create_connection((a.host, a.port), timeout=5)
    c.settimeout(5)
    c.sendall(b"AMQP\x00\x00\x09\x01")
    try:
        data = c.recv(64)
    except (socket.timeout, ConnectionError):
        data = b""
    c.close()
    if data[:1] == b"\x01":
        r.no("plaintext-on-tls-port", "broker answered a plaintext AMQP header with a frame")
    else:
        r.ok("plaintext-on-tls-port: no AMQP handshake without TLS")


def sc_bad_auth(a, r):
    for who, pw in (("guest", "guest"), (a.user, "not-the-password")):
        try:
            open_conn(a, user=who, password=pw).close()
            r.no("auth-" + who, "login accepted")
        except (ConnectionError, Closed):
            r.ok("auth refused for %s with a bad password" % who)
        except (ssl.SSLError, ValueError, socket.timeout) as e:
            r.no("auth-" + who, "failed before authentication, so nothing was proven: %s" % e)


def sc_acl(a, r):
    c = open_conn(a)
    try:
        c.method(1, 50, 10, struct.pack(">H", 0) + shortstr("rogue") + b"\x02" + table({}))   # durable declare
        c.expect(1, 50, 11)
        r.no("app-cannot-declare", "queue.declare of a new queue succeeded")
    except Closed as e:
        r.ok("app cannot declare queues (%s)" % e.code) if e.code == 403 else r.no("app-cannot-declare", str(e))
    c.close()
    c = open_conn(a)
    c.confirm_select()
    c.publish("orders.dlx", "orders.dead", b"x")
    try:
        c.wait_confirm(5)
        r.no("app-cannot-write-dlx", "publish to orders.dlx was confirmed")
    except Closed as e:
        r.ok("app cannot publish to orders.dlx (%s)" % e.code) if e.code == 403 else r.no("app-cannot-write-dlx", str(e))
    c.close()
    c = open_conn(a)
    try:
        c.method(1, 60, 70, struct.pack(">H", 0) + shortstr("orders.dead") + b"\x00")
        c.next_method()
        r.no("app-cannot-read-dead", "basic.get on orders.dead succeeded")
    except Closed as e:
        r.ok("app cannot read orders.dead (%s)" % e.code) if e.code == 403 else r.no("app-cannot-read-dead", str(e))
    c.close()
    # the default exchange reaches ANY queue by name: the app user has no write right on amq.default
    for key in ("orders.dead", "orders.work"):
        c = open_conn(a)
        c.confirm_select()
        c.publish("", key, b"via-default-exchange")
        try:
            c.wait_confirm(5)
            r.no("app-default-exchange-" + key, "a publish through the default exchange to %s was confirmed" % key)
        except Closed as e:
            r.ok("app cannot publish through the default exchange to %s (%s)" % (key, e.code)) if e.code == 403 else r.no("app-default-exchange-" + key, str(e))
        c.close()
    # management API (TLS): only an administrator/monitoring tag may use it
    ctx = ssl.create_default_context(cafile=a.cafile)
    for who, pwf, want in ((a.user, a.password_file, 401), (a.admin_user, a.admin_password_file, 200), (a.monitor_user, a.monitor_password_file, 200)):
        if not who:
            continue
        h = http.client.HTTPSConnection("localhost" if a.host == "127.0.0.1" else a.host, a.mgmt_port, context=ctx, timeout=10)
        h.request("GET", "/api/overview", headers={"Authorization": "Basic " + base64.b64encode(("%s:%s" % (who, open(pwf).read())).encode()).decode()})
        st = h.getresponse().status
        h.close()
        r.ok("management API: %s -> %d" % (who, st)) if st == want else r.no("management-" + who, "HTTP %d, wanted %d" % (st, want))
    # an administrator-only call must be refused to the app user even with a valid login
    h = http.client.HTTPSConnection("localhost" if a.host == "127.0.0.1" else a.host, a.mgmt_port, context=ctx, timeout=10)
    h.request("DELETE", "/api/queues/app/orders.dead", headers={"Authorization": "Basic " + base64.b64encode(("%s:%s" % (a.user, open(a.password_file).read())).encode()).decode()})
    st = h.getresponse().status
    h.close()
    r.ok("app user cannot administer: DELETE queue -> %d" % st) if st in (401, 403) else r.no("app-cannot-administer", "HTTP %d" % st)


def sc_publish(a, r):
    c = open_conn(a)
    c.confirm_select()
    for i in range(a.count):
        c.publish("orders.ex", "orders.created", ("%s-%d" % (a.tag, i)).encode())
        acked, returned = c.wait_confirm()
        r.ok("publish %d confirmed" % i) if acked and not returned else r.no("publish-%d" % i, "acked=%s returned=%s" % (acked, returned))
    c.publish("orders.ex", "orders.nobody", b"unroutable")
    acked, returned = c.wait_confirm()
    r.ok("mandatory publish to an unbound key: basic.return, then ack") if acked and returned else r.no("mandatory-return", "acked=%s returned=%s" % (acked, returned))
    c.close()


def sc_drain(a, r):
    c = open_conn(a)
    bodies = []
    while True:
        m = c.get(a.queue)
        if m is None:
            break
        headers, body = m
        bodies.append((body.decode(), headers))
    for b, h in bodies:
        print("MSG %s first-death-reason=%s first-death-queue=%s" % (b, h.get("x-first-death-reason"), h.get("x-first-death-queue")))
    print("COUNT %d" % len(bodies))
    c.close()


def sc_poison(a, r):
    c = open_conn(a)
    c.confirm_select()
    c.publish("orders.ex", "orders.created", b"poison-" + a.tag.encode())
    acked, _ = c.wait_confirm()
    r.ok("poison message confirmed") if acked else r.no("poison-confirm", "not acked")
    c.method(1, 60, 10, struct.pack(">IHB", 0, 1, 0))
    c.expect(1, 60, 11)
    c.method(1, 60, 20, struct.pack(">H", 0) + shortstr("orders.work") + shortstr("probe") + b"\x00" + table({}))
    c.expect(1, 60, 21)
    deliveries = 0
    deadline = time.time() + 30
    while time.time() < deadline:
        try:
            _, cm, args = c.next_method(4)
        except socket.timeout:
            break
        if cm != (60, 60):
            continue
        tag = struct.unpack(">Q", args[1 + args[0]:9 + args[0]])[0]
        c.read_message()
        deliveries += 1
        c.method(1, 60, 90, struct.pack(">QB", tag, 1))     # basic.reject, requeue=true
    print("INFO deliveries before dead-lettering: %d (delivery-limit 5: the first delivery plus 5 redeliveries = 6 expected)" % deliveries)
    r.ok("poison message stopped looping after %d deliveries" % deliveries) if deliveries == 6 else r.no("poison-limit", "%d deliveries" % deliveries)
    c.close()


def sc_blocked(a, r):
    c = open_conn(a)
    c.confirm_select()
    c.publish("orders.ex", "orders.created", b"blocked-" + a.tag.encode())
    c.s.settimeout(3)
    got = None
    t0 = time.time()
    try:
        acked, _ = c.wait_confirm(3)
        got = acked
    except socket.timeout:
        got = None
    print("INFO t=%.1fs first-confirm=%s notifications=%s" % (time.time() - t0, got, c.blocked))
    if got is None:
        print("MARK UNCONFIRMED-WHILE-ALARM")
        sys.stdout.flush()
        try:
            acked, _ = c.wait_confirm(30)
        except socket.timeout:
            acked = False
        r.ok("publisher confirmed after the alarm cleared") if acked else r.no("blocked-recover", "no confirm within 30s of the alarm clearing")
    else:
        r.no("blocked", "the publish was confirmed while the alarm was set")
    c.close()


def main():
    p = argparse.ArgumentParser()
    p.add_argument("scenario", choices=["plain-refused", "bad-auth", "acl", "publish", "drain", "poison", "blocked"])
    p.add_argument("--host", default="127.0.0.1")
    p.add_argument("--port", type=int, default=5671)
    p.add_argument("--mgmt-port", type=int, default=15671)
    p.add_argument("--cafile", required=True)
    p.add_argument("--user", required=True)
    p.add_argument("--password-file", required=True)
    p.add_argument("--vhost", default="app")
    p.add_argument("--admin-user")
    p.add_argument("--admin-password-file")
    p.add_argument("--monitor-user")
    p.add_argument("--monitor-password-file")
    p.add_argument("--count", type=int, default=3)
    p.add_argument("--tag", default="t")
    p.add_argument("--queue", default="orders.work")
    a = p.parse_args()
    r = Result()
    try:
        {"plain-refused": sc_plain_refused, "bad-auth": sc_bad_auth, "acl": sc_acl, "publish": sc_publish,
         "drain": sc_drain, "poison": sc_poison, "blocked": sc_blocked}[a.scenario](a, r)
    except (Closed, ConnectionError, OSError, ValueError, ssl.SSLError) as e:
        r.no(a.scenario, "%s: %s" % (type(e).__name__, e))
    sys.exit(1 if r.bad else 0)


if __name__ == "__main__":
    main()
