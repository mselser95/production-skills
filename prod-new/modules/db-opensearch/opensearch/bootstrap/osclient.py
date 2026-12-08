"""osclient.py - a minimal verified-TLS REST client for OpenSearch (python3 standard library only).

The password is read from a FILE and sent as an Authorization header built in-process: it is never on argv, never in the
environment. TLS is always verified against the given CA and plain http:// is refused.
"""
import base64
import json
import re
import time
import sys
sys.dont_write_bytecode = True
import ssl
import urllib.error
import urllib.request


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
        self.opener = urllib.request.build_opener(_NoRedirect, urllib.request.ProxyHandler({}), urllib.request.HTTPSHandler(context=self.ctx))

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
        for attempt in range(4):  # a refused CONNECTION (nothing was sent) is retried; an HTTP answer never is
            try:
                with self.opener.open(req, timeout=self.timeout) as r:
                    status, raw = r.status, r.read()
            except urllib.error.HTTPError as e:
                status, raw = e.code, e.read()
            except urllib.error.URLError as e:
                if not isinstance(e.reason, ConnectionRefusedError) or attempt == 3:
                    raise
                time.sleep(1.5)
                continue
            break
        text = raw.decode("utf-8", "replace")
        try:
            return status, json.loads(text)
        except ValueError:
            return status, text
