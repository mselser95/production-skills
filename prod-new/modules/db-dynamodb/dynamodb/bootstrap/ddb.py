"""ddb.py - the smallest DynamoDB JSON-API client, python3 standard library only (urllib). EMULATOR ONLY.

DynamoDB Local accepts ANY credentials and does not verify the signature: the Authorization header below is a fixed dummy with an
all-zero signature, which is NOT SigV4. The real service refuses it. That is deliberate: this client cannot talk to AWS, and
ALLOWED_HOSTS refuses every endpoint that is not the local compose service or loopback.

    call("Query", {...}) -> response dict; a service error raises DdbError(code, message, body).
"""
import http.client
import json
import os
import socket
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import urllib.response

# What a failed HTTP EXCHANGE raises (an HTTP error status is a DdbError instead): connection refused / reset, a socket timeout and URLError are all OSError,
# a broken response is an http.client.HTTPException. retry.py and the tests take the tuple (and socket / urllib) from here: no other file imports a network module.
TRANSPORT_ERRORS = (OSError, http.client.HTTPException)
ALLOWED_HOSTS = ("dynamodb", "localhost", "127.0.0.1")
SENT = []   # (test, operation, TableName, IndexName, expressions) of every request this process sent: the behaviour run checks it.
_current_test = None


def _expressions(node, out):
    """Every KeyConditionExpression / ConditionExpression in a request (also inside TransactItems), whitespace collapsed."""
    if isinstance(node, dict):
        for k, v in node.items():
            if k in ("KeyConditionExpression", "ConditionExpression") and isinstance(v, str):
                out.append(" ".join(v.split()))
            else:
                _expressions(v, out)
    elif isinstance(node, list):
        for x in node:
            _expressions(x, out)
    return tuple(out)


def begin_test(name):
    """Called by the behaviour test's main() before each test: the record then says WHICH test sent each operation."""
    global _current_test
    _current_test = name
ENDPOINT = os.environ.get("DDB_ENDPOINT", "http://dynamodb:8000")
DUMMY_AUTH = "AWS4-HMAC-SHA256 Credential=local/20260101/us-east-1/dynamodb/aws4_request, SignedHeaders=host, Signature=" + "0" * 64


class DdbError(Exception):
    def __init__(self, code, message, body):
        super().__init__("%s: %s" % (code, message))
        self.code, self.message, self.body = code, message, body


# THE CLOSED WORLD of operations this client will put on the wire (the check reads this set; the module's IAM policies are derived from the calls). Anything else
# (DeleteTable, ExecuteStatement, Restore*, resource policies, backups, import/export, tags, a global-table change) is refused BEFORE a socket is opened.
OPERATIONS = frozenset({"DescribeTable", "DescribeTimeToLive", "DescribeContinuousBackups", "GetItem", "Query", "BatchGetItem", "BatchWriteItem", "PutItem", "UpdateItem",
                        "TransactWriteItems", "CreateTable", "UpdateTable", "UpdateTimeToLive", "UpdateContinuousBackups"})
SCHEMES = ("http", "https")
MAX_RESPONSE_BYTES = 32 * 1024 * 1024   # a BatchGetItem answer is at most 16 MB; a body past this is refused, never buffered whole
_CHUNK = 64 * 1024


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    """A redirect is never followed: the endpoint was checked against ALLOWED_HOSTS, its Location (a metadata address, another host) was not."""
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class _Watch:
    """The WATCHDOG of one call: every socket the call opens is recorded, and at the deadline they are shut down, whatever phase the call is in (connect, status line, headers,
    body). A per-socket timeout alone is not a deadline: a server that sends one byte inside each timeout keeps a read alive for as long as it likes."""
    def __init__(self, seconds):
        self.socks, self.fired = [], threading.Event()
        self.timer = threading.Timer(seconds, self._fire)
        self.timer.daemon = True

    def _fire(self):
        self.fired.set()
        for sk in list(self.socks):
            try:
                sk.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            try:
                sk.close()
            except OSError:
                pass


def _watched(base, watch):
    class Conn(base):
        def connect(self):
            super().connect()
            watch.socks.append(self.sock)
    return Conn


def _opener(handlers=(), watch=None):
    """No environment proxy (an http_proxy variable cannot reroute the request), no redirect, and the default HTTPS handler (certificates verified). With a `watch`, the HTTP and
    HTTPS connections register their socket so the watchdog can end a call that is still waiting at its deadline."""
    extra = []
    if watch is not None:
        class H(urllib.request.HTTPHandler):
            def http_open(self, req):
                return self.do_open(_watched(http.client.HTTPConnection, watch), req)

        class S(urllib.request.HTTPSHandler):
            def https_open(self, req):
                return self.do_open(_watched(http.client.HTTPSConnection, watch), req)
        extra = [H(), S()]
    return urllib.request.build_opener(urllib.request.ProxyHandler({}), _NoRedirect, *extra, *handlers)


def _read_all(resp, deadline, watch):
    """The body, at most MAX_RESPONSE_BYTES. read1 returns after ONE receive, so the deadline is looked at after every receive; the watchdog (_Watch) ends a receive that is still
    blocked at the deadline, so a server that drips bytes cannot stretch the call past it by more than a scheduling margin."""
    out, size = [], 0
    while True:
        if time.monotonic() > deadline:
            raise TimeoutError("the response did not finish within its deadline")
        chunk = resp.read1(_CHUNK)
        if not chunk:
            if watch.fired.is_set():   # an end of body that the watchdog caused is a timeout, never a short answer
                raise TimeoutError("the response did not finish within its deadline")
            return b"".join(out)
        size += len(chunk)
        if size > MAX_RESPONSE_BYTES:
            raise DdbError("ResponseTooLarge", "the response body passed %d bytes" % MAX_RESPONSE_BYTES, {})
        out.append(chunk)


def _json_object(raw, what):
    try:
        doc = json.loads(raw.decode("utf-8"))
    except ValueError:   # JSONDecodeError and UnicodeDecodeError: a body that is not JSON is a named error, never a traceback
        raise DdbError("MalformedResponse", "%s is not JSON" % what, {}) from None
    if not isinstance(doc, dict):
        raise DdbError("MalformedResponse", "%s is not a JSON object" % what, {})
    return doc


def endpoint_problem(url):
    """Why this endpoint is refused (None when it is the local emulator): an http(s) URL, no credentials in it, a host from ALLOWED_HOSTS."""
    try:
        parts = urllib.parse.urlparse(url)
        host, _port = parts.hostname, parts.port   # .port raises ValueError for a non-numeric port
    except (ValueError, AttributeError):
        return "%r is not a URL" % (url,)
    if parts.scheme not in SCHEMES or parts.username is not None or parts.password is not None or host not in ALLOWED_HOSTS:
        return "this client talks to the local emulator only: scheme in (%s), no credentials in the URL, host in (%s); got scheme %r host %r" % (
            ", ".join(SCHEMES), ", ".join(ALLOWED_HOSTS), parts.scheme, host)
    return None


def call(op, payload, endpoint=None, timeout=20, _handlers=()):
    if op not in OPERATIONS:
        raise DdbError("OperationRefused", "operation %r is not in the client's allowlist (%s)" % (op, ", ".join(sorted(OPERATIONS))), {})
    url = endpoint or ENDPOINT
    host = urllib.parse.urlparse(url).hostname
    if host not in ALLOWED_HOSTS:
        raise SystemExit("refusing endpoint host %r: this client talks to the local emulator only (%s)" % (host, ", ".join(ALLOWED_HOSTS)))
    problem = endpoint_problem(url)   # the scheme, a credential in the URL, a malformed port: the host alone is not the whole endpoint
    if problem:
        raise SystemExit("refusing endpoint: " + problem)
    SENT.append((_current_test, op, payload.get("TableName"), payload.get("IndexName"), _expressions(payload, [])))
    req = urllib.request.Request(
        url, data=json.dumps(payload).encode("utf-8"), method="POST",
        headers={"Content-Type": "application/x-amz-json-1.0", "X-Amz-Target": "DynamoDB_20120810." + op, "Authorization": DUMMY_AUTH})
    deadline = time.monotonic() + timeout
    watch = _Watch(timeout)
    watch.timer.start()
    try:
        with _opener(_handlers, watch).open(req, timeout=timeout) as resp:
            return _json_object(_read_all(resp, deadline, watch), "the response")
    except urllib.error.HTTPError as e:
        if 300 <= e.code < 400:
            raise DdbError("RedirectRefused", "the endpoint answered %d: a redirect is never followed" % e.code, {}) from None
        body = _json_object(e.read(MAX_RESPONSE_BYTES) or b"{}", "the error body")
        code = str(body.get("__type", "Unknown")).split("#")[-1]
        raise DdbError(code, body.get("message", body.get("Message", "")), body) from None
    except (OSError, http.client.HTTPException) as e:
        if watch.fired.is_set():   # the watchdog shut the socket: the outcome is UNKNOWN (a transport error), and the retry layer never re-sends a write on one
            raise TimeoutError("the call did not finish within its %ss deadline" % timeout) from None
        raise
    finally:
        watch.timer.cancel()
