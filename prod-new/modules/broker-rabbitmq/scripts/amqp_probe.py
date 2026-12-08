#!/usr/bin/env python3
"""amqp_probe.py - a minimal AMQP 0-9-1 client (stdlib only) for scripts/rabbitmq-live.sh.

It exists so the live lane needs no client library pin: it speaks exactly the frames the drills
need (publisher confirms and nacks, mandatory returns, basic.get, consume + qos + ack/reject, connection.blocked, configure
refusals) and
nothing else. It is a test probe, NOT a client to build services on: use a maintained library.

  python3 -I amqp_probe.py <scenario> --host H --port P --cafile CA --user U --password-file F [...]

Passwords are read from a file, never from argv or the environment. Every scenario prints lines
`PASS <name>` / `FAIL <name>: <why>` / `INFO <text>` and exits 1 on any FAIL.
"""
import argparse, http.client, json, socket, ssl, struct, sys, time, base64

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
        elif isinstance(v, int):
            out += b"I" + struct.pack(">i", v)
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
        headers, body, _mid = self.read_message_props()
        return headers, body

    def read_message_props(self):
        """Like read_message, plus the message-id property (None when absent): (headers, body, message_id)."""
        self.s.settimeout(10)
        t, _, p = self.frame()
        if t != 2:
            raise ValueError("expected a content header")
        size, flags = struct.unpack(">QH", p[4:14])
        off, headers, mid = 14, {}, None
        if flags & 0x8000:
            off += 1 + p[off]
        if flags & 0x4000:
            off += 1 + p[off]
        if flags & 0x2000:
            headers, off = read_table(p, off)
        if flags & 0x1000:
            off += 1
        if flags & 0x0800:
            off += 1
        for bit in (0x0400, 0x0200, 0x0100):
            if flags & bit:
                off += 1 + p[off]
        if flags & 0x0080:
            mid = p[off + 1:off + 1 + p[off]].decode()
        body = b""
        while len(body) < size:
            t, _, p = self.frame()
            body += p
        return headers, body, mid

    def confirm_select(self):
        self.method(1, 85, 10, b"\x00")
        self.expect(1, 85, 11)

    def publish(self, exchange, key, body, mandatory=True, mid=None):
        self.method(1, 60, 40, struct.pack(">H", 0) + shortstr(exchange) + shortstr(key) + (b"\x01" if mandatory else b"\x00"))
        if mid is None:
            self.content(1, body, b"\x02", 0x1000)
        else:
            self.content(1, body, b"\x02" + shortstr(mid), 0x1080)
        self.seq = getattr(self, "seq", 0) + 1
        self.pending = getattr(self, "pending", set()) | {self.seq}

    def wait_all(self, timeout=30):
        """Resolve EVERY publish still pending (pipelined confirms, single or multiple): returns (acked, nacked)."""
        acked = nacked = 0
        while self.pending:
            _, cm, args = self.next_method(timeout)
            if cm == (60, 50):
                self.read_message()
            elif cm in ((60, 80), (60, 120)):
                (tag,) = struct.unpack(">Q", args[:8])
                multiple = bool(args[8] & 1)
                done = {t for t in self.pending if t <= tag} if multiple else ({tag} & self.pending)
                self.pending -= done
                if cm == (60, 80):
                    acked += len(done)
                else:
                    nacked += len(done)
        return acked, nacked

    def qos(self, n):
        if n > 0:
            self.method(1, 60, 10, struct.pack(">IHB", 0, n, 0))
            self.expect(1, 60, 11)

    def consume(self, queue, ctag="probe"):
        self.method(1, 60, 20, struct.pack(">H", 0) + shortstr(queue) + shortstr(ctag) + b"\x00" + table({}))
        self.expect(1, 60, 21)

    def next_delivery(self, timeout):
        """The next basic.deliver as a dict (tag, redelivered, body, mid); socket.timeout when the consumer stays idle."""
        while True:
            _, cm, args = self.next_method(timeout)
            if cm != (60, 60):
                continue
            n = args[0]
            (tag,) = struct.unpack(">Q", args[1 + n:9 + n])
            redelivered = bool(args[9 + n] & 1)
            _h, body, mid = self.read_message_props()
            return {"tag": tag, "redelivered": redelivered, "body": body, "mid": mid}

    def ack(self, tag, multiple=False):
        self.method(1, 60, 80, struct.pack(">QB", tag, 1 if multiple else 0))

    def reject(self, tag, requeue=True):
        self.method(1, 60, 90, struct.pack(">QB", tag, 1 if requeue else 0))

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
    # a poison message and a good one share the queue: the good one is acked, the poison one is rejected (requeue) on
    # every delivery until the broker dead-letters it; afterwards the main queue still carries a fresh message.
    c = open_conn(a)
    c.confirm_select()
    c.publish("orders.ex", "orders.created", b"poison-" + a.tag.encode())
    c.publish("orders.ex", "orders.created", b"good-" + a.tag.encode())
    acked, nacked = c.wait_all()
    r.ok("poison and good message confirmed") if (acked, nacked) == (2, 0) else r.no("poison-confirm", "acked=%d nacked=%d" % (acked, nacked))
    c.qos(a.prefetch)                       # prefetch 1 would queue the good message BEHIND the requeued poison one (observed): see README
    c.consume("orders.work")
    deliveries = goods = 0
    order = []
    while True:
        try:
            d = c.next_delivery(4)
        except socket.timeout:
            break
        if d["body"].startswith(b"good-"):
            goods += 1
            order.append("good")
            c.ack(d["tag"])
        else:
            deliveries += 1
            order.append("poison")
            c.reject(d["tag"])      # basic.reject, requeue=true
    print("INFO deliveries before dead-lettering: %d (delivery-limit 5: the first delivery plus 5 redeliveries = 6 expected)" % deliveries)
    r.ok("poison message stopped looping after %d deliveries" % deliveries) if deliveries == 6 else r.no("poison-limit", "%d deliveries" % deliveries)
    print("INFO delivery order: %s" % " ".join(order))
    last_poison = max((i for i, x in enumerate(order) if x == "poison"), default=-1)
    r.ok("the good message was delivered once, acked, and BEFORE the last poison delivery (no head-of-line blocking)") if goods == 1 and order.index("good") < last_poison else r.no("poison-flow", "good delivered %d times, order %s" % (goods, " ".join(order)))
    c.close()
    c = open_conn(a)
    c.confirm_select()
    c.publish("orders.ex", "orders.created", b"after-" + a.tag.encode())
    acked, nacked = c.wait_all()
    m = c.get("orders.work")
    ok = (acked, nacked) == (1, 0) and m is not None and m[1] == b"after-" + a.tag.encode()
    r.ok("the main queue keeps flowing after the poison message was dead-lettered") if ok else r.no("poison-flow-after", "acked=%d nacked=%d got=%s" % (acked, nacked, m and m[1]))
    c.close()


def declared_max_length(path):
    """max-length of the orders-work policy, parsed from the (rendered or source) definitions JSON: key order does not matter."""
    with open(path) as fh:
        defs = json.load(fh)
    pols = [p for p in defs.get("policies", []) if p.get("name") == "orders-work"]
    if len(pols) != 1 or not isinstance(pols[0].get("definition", {}).get("max-length"), int):
        raise ValueError("%s has no single orders-work policy with an integer max-length" % path)
    return pols[0]["definition"]["max-length"]


def sc_nack(a, r):
    if a.defs:
        a.fill = declared_max_length(a.defs)
    print("DECLARED-MAX-LENGTH %d" % a.fill)
    # fill orders.work to its declared max-length, then every further publish must be NACKED (overflow reject-publish)
    c = open_conn(a)
    c.confirm_select()
    done = 0
    while done < a.fill:
        n = min(500, a.fill - done)
        for i in range(n):
            c.publish("orders.ex", "orders.created", b"fill-%d" % (done + i), mandatory=False)
        acked, nacked = c.wait_all()
        if nacked:
            r.no("nack-fill", "%d of the first %d publishes were nacked: the queue was not empty or max-length is lower" % (nacked, done + n))
            c.close()
            return
        done += n
    r.ok("%d publishes confirmed up to the declared max-length" % done)
    res = []
    for i in range(a.extra):
        c.publish("orders.ex", "orders.created", b"over-%d" % i, mandatory=False)
        res.append(c.wait_all())
    nacks = sum(1 for x in res if x[1] == 1 and x[0] == 0)
    admitted = sum(1 for x in res if x[0] == 1 and x[1] == 0)
    print("INFO publishes beyond the limit: %s (observed on 4.4.1: the queue admits ONE message past max-length, then nacks)" % res)
    r.ok("publisher confirms surface the refusal: %d of %d publishes beyond max-length were nacked, %d admitted" % (nacks, a.extra, admitted)) if nacks >= 1 and admitted <= 1 and nacks + admitted == a.extra else r.no("nack-overflow", "%d nacked, %d admitted of %d" % (nacks, admitted, a.extra))
    # SAME channel as the nacks: consume from a second connection down to each level (fraction of max-length), then publish again
    remaining = a.fill + admitted
    d = open_conn(a)
    d.qos(500)
    d.consume("orders.work", "drain")
    levels = []
    for frac in (0.95, 0.90, 0.89, 0.88, 0.87, 0.86, 0.85, 0.80, 0.75):
        target = int(round(a.fill * frac))
        last = None
        for i in range(remaining - target):
            last = d.next_delivery(10)["tag"]
            if i % 200 == 199:
                d.ack(last, multiple=True)
        if last is not None:
            d.ack(last, multiple=True)
            remaining = target
        time.sleep(1)
        got = None
        for _ in range(3):
            c.publish("orders.ex", "orders.created", b"resume-%d" % int(frac * 100), mandatory=False)
            acked, nacked = c.wait_all()
            if acked:
                got = True
                remaining += 1
                break
            time.sleep(0.5)
        levels.append((frac, bool(got)))
        print("INFO same channel at %d%% of max-length (%d queued): publish %s" % (frac * 100, remaining, "ACKED" if got else "nacked"))
        if got:
            break
    d.close()
    resumed = [f for f, g in levels if g]
    ok = bool(levels) and levels[0] == (0.95, False) and bool(resumed)
    r.ok("the nacked channel is still refused at 95%% of max-length and publishes again once drained (acked at %d%%)" % int(resumed[0] * 100)) if ok else r.no("nack-resume", "same-channel results per level: %s" % levels)
    c.close()


def sc_prefetch(a, r):
    p = open_conn(a)
    p.confirm_select()
    for i in range(a.total):
        p.publish("orders.ex", "orders.created", b"pf-%d" % i, mandatory=False)
    acked, nacked = p.wait_all()
    r.ok("%d messages queued" % a.total) if (acked, nacked) == (a.total, 0) else r.no("prefetch-seed", "acked=%d nacked=%d" % (acked, nacked))
    p.close()
    c = open_conn(a)
    c.qos(a.prefetch)                       # --prefetch 0 sends no basic.qos: the unbounded consumer the rule forbids
    c.consume("orders.work")
    held = []
    while True:
        try:
            held.append(c.next_delivery(2))
        except socket.timeout:
            break
    print("INFO in-flight (unacked) deliveries: %d, prefetch %d" % (len(held), a.prefetch))
    r.ok("in-flight %d <= prefetch %d, and the window is full" % (len(held), a.prefetch)) if len(held) == a.prefetch else r.no("prefetch-window", "%d deliveries held with prefetch %d" % (len(held), a.prefetch))
    print("MARK HOLDING in-flight=%d" % len(held))
    sys.stdout.flush()
    # the broker's own count of unacked messages: the detailed Prometheus endpoint (15692, reachable here only because the probe
    # shares the broker's network namespace), polled until its collection tick shows the window
    seen, over = None, False
    for _ in range(a.hold):
        h = http.client.HTTPConnection("127.0.0.1", 15692, timeout=10)
        h.request("GET", "/metrics/detailed?family=queue_coarse_metrics&vhost=app")
        text = h.getresponse().read().decode()
        h.close()
        for ln in text.split("\n"):
            if ln.startswith("rabbitmq_detailed_queue_messages_unacked{") and 'queue="orders.work"' in ln:
                seen = int(float(ln.rsplit(" ", 1)[1]))
        if seen is not None and seen > a.prefetch:
            over = True
        if over or (seen == len(held) and held):
            break
        time.sleep(1)
    print("INFO broker-side messages_unacknowledged: %s (prefetch %d)" % (seen, a.prefetch))
    r.ok("the broker itself counts %s unacked (<= prefetch %d)" % (seen, a.prefetch)) if seen == len(held) and held and not over else r.no("prefetch-broker", "broker reports %s unacked for %d held, prefetch %d" % (seen, len(held), a.prefetch))
    if held:
        c.ack(held[0]["tag"])
        try:
            nxt = c.next_delivery(5)
        except socket.timeout:
            r.no("prefetch-refill", "no delivery after an ack freed a slot")
        else:
            try:
                extra = c.next_delivery(2)
                r.no("prefetch-refill", "a second delivery (%s) followed one ack: the window is not bounded" % extra["body"].decode())
            except socket.timeout:
                r.ok("acking one delivery lets exactly one more in (%s), then the window is full again" % nxt["body"].decode())
    c.close()


def sc_crash(a, r):
    ids = ["%s-%d" % (a.tag, i) for i in range(3)]
    p = open_conn(a)
    p.confirm_select()
    for m in ids:
        p.publish("orders.ex", "orders.created", ("order " + m).encode(), mid=m)
    acked, nacked = p.wait_all()
    r.ok("3 messages with message ids confirmed") if (acked, nacked) == (3, 0) else r.no("crash-seed", "acked=%d nacked=%d" % (acked, nacked))
    p.close()
    store, dups = {}, [0]                   # the dedup store stands in for a database unique key on the message id

    def handle(d):
        if a.no_dedup or d["mid"] not in store:
            store[d["mid"]] = store.get(d["mid"], 0) + 1
        else:
            dups[0] += 1

    dead = open_conn(a)
    dead.qos(5)
    dead.consume("orders.work")
    first = [dead.next_delivery(5) for _ in range(3)]
    fresh = all(not d["redelivered"] for d in first)
    r.ok("first consumer got 3 fresh deliveries (redelivered=false)") if fresh else r.no("crash-first", "a first delivery carried redelivered=true")
    handle(first[0])                        # the side effect happened ...
    dead.s.close()                          # ... and the consumer dies before it acked anything
    live = open_conn(a)
    live.qos(5)
    live.consume("orders.work")
    again = []
    try:
        for _ in range(3):
            d = live.next_delivery(15)
            again.append(d)
            handle(d)
            live.ack(d["tag"])
    except socket.timeout:
        pass
    print("INFO redelivered flags: %s message ids: %s" % ([d["redelivered"] for d in again], sorted(d["mid"] for d in again)))
    ok = len(again) == 3 and all(d["redelivered"] for d in again) and sorted(d["mid"] for d in again) == sorted(ids)
    r.ok("the dead consumer's 3 unacked messages were requeued and redelivered with redelivered=true") if ok else r.no("crash-redelivery", "got %d redeliveries" % len(again))
    r.ok("the duplicate was detected by message id: side effects %s, duplicates skipped %d" % (sorted(store.values()), dups[0])) if dups[0] == 1 and sorted(store) == sorted(ids) and all(v == 1 for v in store.values()) else r.no("crash-idempotent", "side effects per id %s, duplicates skipped %d" % (store, dups[0]))
    r.ok("nothing is left in the queue after the acks") if live.get("orders.work") is None else r.no("crash-empty", "a message is still queued")
    live.close()


def sc_reshape(a, r):
    # TEST SUPPORT for the live mutants (admin only): delete orders.work, optionally declare it again with other arguments
    c = open_conn(a)
    c.method(1, 50, 40, struct.pack(">H", 0) + shortstr("orders.work") + b"\x00")
    c.expect(1, 50, 41)
    args = {"classic": {"x-queue-type": "classic"}, "limit-arg": {"x-queue-type": "quorum", "x-delivery-limit": 3}}.get(a.mode)
    if args is not None:
        c.method(1, 50, 10, struct.pack(">H", 0) + shortstr("orders.work") + b"\x02" + table(args))
        c.expect(1, 50, 11)
        c.method(1, 50, 20, struct.pack(">H", 0) + shortstr("orders.work") + shortstr("orders.ex") + shortstr("orders.created") + b"\x00" + table({}))
        c.expect(1, 50, 21)
    r.ok("orders.work reshaped: %s" % a.mode)
    c.close()


def sc_scrub(a, r):
    # TEST SUPPORT (admin only): delete what a mutant may have created (orders.rogue); both deletes are idempotent
    c = open_conn(a)
    c.method(1, 40, 20, struct.pack(">H", 0) + shortstr("orders.rogue") + b"\x00")
    c.expect(1, 40, 21)
    c.method(1, 50, 40, struct.pack(">H", 0) + shortstr("orders.rogue") + b"\x00")
    c.expect(1, 50, 41)
    r.ok("orders.rogue exchange and queue deleted")
    c.close()


def refused(r, name, a, act, want=(403,), **kw):
    """Open a fresh connection and run act(conn); the broker must close the channel with one of `want`."""
    try:
        c = open_conn(a, **kw)
    except (Closed, ConnectionError) as e:
        r.no(name, "refused at connect, so the operation was never tried: %s" % e)
        return
    try:
        act(c)
        r.no(name, "the operation was accepted")
    except Closed as e:
        r.ok("%s (%s)" % (name, e.code)) if e.code in want else r.no(name, str(e))
    c.close()


def sc_authz(a, r):
    # configure rights are admin-only: no declare / delete of exchanges or queues, no bind; another vhost is closed
    def exch_declare(c):
        c.method(1, 40, 10, struct.pack(">H", 0) + shortstr("orders.rogue") + shortstr("direct") + b"\x02" + table({}))
        c.expect(1, 40, 11)

    def exch_delete(name):
        def f(c):
            c.method(1, 40, 20, struct.pack(">H", 0) + shortstr(name) + b"\x00")
            c.expect(1, 40, 21)
        return f

    def queue_delete(c):
        c.method(1, 50, 40, struct.pack(">H", 0) + shortstr("orders.work") + b"\x00")
        c.expect(1, 50, 41)

    def queue_declare(c):
        c.method(1, 50, 10, struct.pack(">H", 0) + shortstr("orders.rogue") + b"\x02" + table({}))
        c.expect(1, 50, 11)

    def queue_bind(c):
        c.method(1, 50, 20, struct.pack(">H", 0) + shortstr("orders.work") + shortstr("orders.ex") + shortstr("rogue") + b"\x00" + table({}))
        c.expect(1, 50, 21)

    refused(r, "%s cannot declare an exchange" % a.user, a, exch_declare)
    refused(r, "%s cannot delete exchange orders.ex" % a.user, a, exch_delete("orders.ex"))
    refused(r, "%s cannot delete exchange orders.dlx" % a.user, a, exch_delete("orders.dlx"))
    refused(r, "%s cannot declare a queue" % a.user, a, queue_declare)
    refused(r, "%s cannot delete queue orders.work" % a.user, a, queue_delete)
    refused(r, "%s cannot bind a queue" % a.user, a, queue_bind)
    open_conn(a).close()
    r.ok("control: %s opens vhost %s" % (a.user, a.vhost))
    for vh in a.other_vhost:
        try:
            open_conn(a, vhost=vh).close()
            r.no("vhost-" + vh, "%s opened vhost %s" % (a.user, vh))
        except Closed as e:
            r.ok("%s cannot open vhost %s (%s)" % (a.user, vh, e)) if e.code == 530 and e.scope == "connection" else r.no("vhost-" + vh, "closed with %s, wanted 530 NOT_ALLOWED" % e)
        except ConnectionError as e:
            r.no("vhost-" + vh, "the socket dropped with no AMQP reply code: %s" % e)


def sc_monitor(a, r):
    open_conn(a).close()
    r.ok("control: %s can open vhost %s" % (a.user, a.vhost))

    def pub(c):
        c.confirm_select()
        c.publish("orders.ex", "orders.created", b"monitor-write")
        c.wait_confirm(5)

    def get(c):
        c.method(1, 60, 70, struct.pack(">H", 0) + shortstr("orders.work") + b"\x00")
        c.next_method()

    def consume(c):
        c.qos(1)
        c.consume("orders.work")

    refused(r, "%s cannot publish" % a.user, a, pub)
    refused(r, "%s cannot basic.get" % a.user, a, get)
    refused(r, "%s cannot consume" % a.user, a, consume)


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
    p.add_argument("scenario", choices=["plain-refused", "bad-auth", "acl", "publish", "drain", "poison", "blocked", "nack", "prefetch", "crash", "authz", "monitor", "reshape", "scrub"])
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
    p.add_argument("--fill", type=int, default=10000)
    p.add_argument("--defs")
    p.add_argument("--extra", type=int, default=5)
    p.add_argument("--prefetch", type=int, default=3)
    p.add_argument("--total", type=int, default=20)
    p.add_argument("--hold", type=int, default=15)
    p.add_argument("--mode", default="delete")
    p.add_argument("--no-dedup", action="store_true")
    p.add_argument("--other-vhost", action="append", default=[])
    a = p.parse_args()
    r = Result()
    try:
        {"plain-refused": sc_plain_refused, "bad-auth": sc_bad_auth, "acl": sc_acl, "publish": sc_publish,
         "drain": sc_drain, "poison": sc_poison, "blocked": sc_blocked, "nack": sc_nack, "prefetch": sc_prefetch,
         "crash": sc_crash, "authz": sc_authz, "monitor": sc_monitor, "reshape": sc_reshape, "scrub": sc_scrub}[a.scenario](a, r)
    except (Closed, ConnectionError, OSError, ValueError, ssl.SSLError) as e:
        r.no(a.scenario, "%s: %s" % (type(e).__name__, e))
    sys.exit(1 if r.bad else 0)


if __name__ == "__main__":
    main()
