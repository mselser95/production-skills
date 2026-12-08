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
import urllib.error
import urllib.parse
import urllib.request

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


def call(op, payload, endpoint=None, timeout=20):
    url = endpoint or ENDPOINT
    host = urllib.parse.urlparse(url).hostname
    if host not in ALLOWED_HOSTS:
        raise SystemExit("refusing endpoint host %r: this client talks to the local emulator only (%s)" % (host, ", ".join(ALLOWED_HOSTS)))
    SENT.append((_current_test, op, payload.get("TableName"), payload.get("IndexName"), _expressions(payload, [])))
    req = urllib.request.Request(
        url, data=json.dumps(payload).encode("utf-8"), method="POST",
        headers={"Content-Type": "application/x-amz-json-1.0", "X-Amz-Target": "DynamoDB_20120810." + op, "Authorization": DUMMY_AUTH})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        body = json.loads(e.read().decode("utf-8") or "{}")
        code = str(body.get("__type", "Unknown")).split("#")[-1]
        raise DdbError(code, body.get("message", body.get("Message", "")), body) from None
