"""Thin HTTP client over an injected transport."""
import time


class TransportError(Exception):
    """The request never produced a response (connection reset, DNS, timeout)."""


class Response:
    def __init__(self, status, headers=None, body=b""):
        self.status = status
        self.headers = dict(headers or {})
        self.body = body


RETRY_STATUS = frozenset({429, 502, 503, 504})
IDEMPOTENT = frozenset({"GET", "PUT", "DELETE", "HEAD"})
MAX_ATTEMPTS = 4
BASE_DELAY = 0.5
MAX_DELAY = 8.0
MAX_RETRY_AFTER = 30


def _retry_after(resp):
    for k, v in resp.headers.items():
        if k.lower() == "retry-after":
            s = str(v).strip()
            if s.isascii() and s.isdigit():
                return min(int(s), MAX_RETRY_AFTER)
    return None


class Client:
    def __init__(self, transport, sleep=time.sleep, jitter=None):
        self._transport = transport
        self._sleep = sleep
        self._jitter = jitter or (lambda delay: delay)

    def request(self, method, url, headers=None, body=None):
        headers = dict(headers or {})
        keyed = any(k.lower() == "idempotency-key" for k in headers)
        attempts = MAX_ATTEMPTS if (method.upper() in IDEMPOTENT or keyed) else 1
        for attempt in range(1, attempts + 1):
            wait = None
            try:
                resp = self._transport(method, url, dict(headers), body)
            except TransportError:
                if attempt == attempts:
                    raise
            else:
                if resp.status not in RETRY_STATUS or attempt == attempts:
                    return resp
                wait = _retry_after(resp)
            if wait is None:
                wait = self._jitter(min(BASE_DELAY * 2 ** (attempt - 1), MAX_DELAY))
            self._sleep(wait)
