"""osclient.py - a minimal verified-TLS REST client for OpenSearch (python3 standard library only).

The password is read from a FILE and sent as an Authorization header built in-process: it is never on argv, never in the
environment. TLS is always verified against the given CA and plain http:// is refused.
"""
import base64
import json
import time
import sys
sys.dont_write_bytecode = True
import ssl
import urllib.error
import urllib.request


class Client:
    def __init__(self, url, ca, user, password_file, timeout=30):
        if not url.startswith("https://"):
            raise SystemExit("osclient: only https:// is accepted (got %r)" % url.split("//")[0])
        with open(password_file, encoding="utf-8") as fh:
            pw = fh.read().rstrip("\n")
        if not pw:
            raise SystemExit("osclient: empty password file")
        self.url = url.rstrip("/")
        self.auth = "Basic " + base64.b64encode(("%s:%s" % (user, pw)).encode()).decode()
        self.ctx = ssl.create_default_context(cafile=ca)
        self.timeout = timeout

    def call(self, method, path, body=None, ndjson=None):
        """Return (status, parsed-json-or-text). Never raises on an HTTP error status."""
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
                with urllib.request.urlopen(req, context=self.ctx, timeout=self.timeout) as r:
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
