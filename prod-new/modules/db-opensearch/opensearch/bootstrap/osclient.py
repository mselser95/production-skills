"""osclient.py - a minimal verified-TLS REST client for OpenSearch (python3 standard library only).

The password is read from a FILE and sent as an Authorization header built in-process: it is never on argv, never in the
environment. TLS is always verified against the given CA and plain http:// is refused.
"""
import base64
import http.client
import json
import os
import re
import socket
import threading
import time
import sys
sys.dont_write_bytecode = True
import ssl
import urllib.error
import urllib.request


HTTP = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "conf", "migration-limits.json")))["http"]


class ResponseRefused(OSError):
    """The answer is larger than the pinned cap. For a write its outcome is UNKNOWN: the caller never re-sends it."""


class DeadlineExceeded(OSError):
    """The request ran past the pinned OVERALL deadline (the socket timeout alone never fires on a server that sends one byte per interval)."""


class ResponseTruncated(OSError):
    """The body is shorter than the Content-Length the server announced (a cut connection reads as a clean end). For a write its outcome is UNKNOWN: never re-sent."""


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    """A 3xx is an ANSWER, never a hop. urllib would follow it and carry the Authorization header to whatever host (or plain http://) it names, and
    would turn a redirected POST into a GET that answers 200: the caller sees the 3xx as the HTTP status and fails."""
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class Client:
    def __init__(self, url, ca, user, password_file, timeout=30):
        if not url.startswith("https://"):
            raise SystemExit("osclient: only https:// is accepted (got %r)" % url.split("//")[0])
        with open(password_file, encoding="utf-8") as fh:
            pw = fh.read().rstrip("\n")
        if not pw:
            raise SystemExit("osclient: empty password file")
        if not re.fullmatch(r"https://[A-Za-z0-9._\-]+(:[0-9]{1,5})?/?", url):
            raise SystemExit("osclient: the url must be https://host[:port] with no userinfo, path or query")
        self.url = url.rstrip("/")
        self.auth = "Basic " + base64.b64encode(("%s:%s" % (user, pw)).encode()).decode()
        self.ctx = ssl.create_default_context(cafile=ca)
        self.timeout = timeout
        # no redirects, no environment proxy: the credential goes to the one host named, over verified TLS, and nowhere else
        self.deadline = max(HTTP["request_deadline_seconds"], timeout)  # seconds for ONE request, connect to last byte
        self.max_bytes = HTTP["max_response_bytes"]
        self._tl = threading.local()  # the CALLING thread's per-call socket holder: urllib connects in the thread that called, so no state is shared between calls
        self._before_shutdown = lambda: None  # a test seam: runs in the watchdog between its last check and the shutdown
        owner = self

        class _Http(urllib.request.HTTPHandler):
            def http_open(self, req):
                return self.do_open(lambda host, **kw: owner._track(http.client.HTTPConnection(host, **kw)), req)

        class _Https(urllib.request.HTTPSHandler):
            def https_open(self, req):
                return self.do_open(lambda host, **kw: owner._track(http.client.HTTPSConnection(host, context=owner.ctx, **kw)), req)
        self.opener = urllib.request.build_opener(_NoRedirect, urllib.request.ProxyHandler({}), _Http, _Https(context=self.ctx))

    def _track(self, conn):
        """Remember the socket the moment it exists, in THIS call's holder: urllib drops its reference to it once the headers are parsed, and the watchdog must still reach it."""
        connect = conn.connect
        holder = self._tl.holder

        def remember():
            connect()
            holder["sock"] = conn.sock
        conn.connect = remember
        return conn

    def _read(self, fp, end, method="GET"):
        """The body, in chunks: never more than the cap, never past the overall deadline."""
        cl = fp.headers.get("Content-Length") if getattr(fp, "headers", None) is not None else None
        if cl is not None and cl.strip().isdigit() and int(cl) > self.max_bytes:
            raise ResponseRefused("the answer announces %s bytes, the pinned cap is %d" % (cl.strip()[:20], self.max_bytes))
        buf = bytearray()
        while True:
            chunk = fp.read(65536)
            if not chunk:
                hd = fp.headers if getattr(fp, "headers", None) is not None else {}
                announced = hd.get("Content-Length")
                if announced is not None and hd.get("Transfer-Encoding") is None and method != "HEAD" and getattr(fp, "status", getattr(fp, "code", 200)) not in (204, 304):
                    if not announced.strip().isdigit() or int(announced) != len(buf):
                        raise ResponseTruncated("the answer announces Content-Length %s and %d bytes arrived" % (announced.strip()[:20], len(buf)))
                return bytes(buf)
            buf += chunk
            if len(buf) > self.max_bytes:
                raise ResponseRefused("the answer is larger than the pinned cap of %d bytes" % self.max_bytes)
            if time.monotonic() > end:
                raise DeadlineExceeded("the answer was still arriving after the overall deadline of %ss" % self.deadline)

    def call(self, method, path, body=None, ndjson=None):
        """Return (status, parsed-json-or-text). Never raises on an HTTP error status."""
        if method not in ("GET", "POST", "PUT", "DELETE", "HEAD") or not isinstance(path, str) or not path.startswith("/") or re.search(r"[\x00-\x20\x7f\\]", path):
            raise ValueError("osclient: refusing method %r / path %r (a plain absolute path, no whitespace or control characters)" % (method, path))
        data = None
        ctype = "application/json"
        if ndjson is not None:
            data = ("\n".join(json.dumps(x, separators=(",", ":")) for x in ndjson) + "\n").encode()
            ctype = "application/x-ndjson"
        elif body is not None:
            data = json.dumps(body).encode()
        req = urllib.request.Request(self.url + path, data=data, method=method)
        req.add_header("Authorization", self.auth)
        req.add_header("Content-Type", ctype)
        end = time.monotonic() + self.deadline
        done, hit = threading.Event(), []
        holder = {"sock": None}  # this call's socket and nobody else's
        self._tl.holder = holder

        def watch():  # past the deadline, shut the socket under whatever is blocked on it (a header or body dripped one byte at a time)
            if done.wait(self.deadline):
                return
            hit.append(1)
            while not done.wait(0.1):
                if done.is_set():  # the call ended between the wait and here
                    return
                self._before_shutdown()
                sk = holder["sock"]
                if sk is not None:
                    try:
                        sk.shutdown(socket.SHUT_RDWR)
                    except OSError:
                        pass
        wd = threading.Thread(target=watch, daemon=True)
        wd.start()
        try:
            for attempt in range(4):  # a refused CONNECTION (nothing was sent) is retried; an HTTP answer never is
                try:
                    with self.opener.open(req, timeout=self.timeout) as r:
                        status, raw = r.status, self._read(r, end, method)
                except urllib.error.HTTPError as e:
                    status, raw = e.code, self._read(e, end, method)
                except urllib.error.URLError as e:
                    if not isinstance(e.reason, ConnectionRefusedError) or attempt == 3:
                        raise
                    time.sleep(1.5)
                    continue
                break
        except (OSError, http.client.HTTPException) as e:
            if hit and not isinstance(e, (ResponseRefused, DeadlineExceeded)):
                raise DeadlineExceeded("no complete answer within the overall deadline of %ss (%s)" % (self.deadline, type(e).__name__)) from e
            raise
        finally:
            done.set()
            wd.join(2.0)  # it wakes on done at once; the bound only keeps a stuck watchdog from holding the caller
        text = raw.decode("utf-8", "replace")
        try:
            return status, json.loads(text)
        except ValueError:
            return status, text
