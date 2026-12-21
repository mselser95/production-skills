"""Thin HTTP client over an injected transport."""
import time


class TransportError(Exception):
    """The request never produced a response (connection reset, DNS, timeout)."""


class Response:
    def __init__(self, status, headers=None, body=b""):
        self.status = status
        self.headers = dict(headers or {})
        self.body = body


class Client:
    def __init__(self, transport, sleep=time.sleep, jitter=None):
        self._transport = transport
        self._sleep = sleep
        self._jitter = jitter or (lambda delay: delay)

    def request(self, method, url, headers=None, body=None):
        last = None
        for attempt in range(4):
            try:
                resp = self._transport(method, url, dict(headers or {}), body)
            except TransportError as exc:
                last = exc
            else:
                if resp.status < 500:
                    return resp
                last = resp
            self._sleep(self._jitter(0.5 * 2 ** attempt))
        if isinstance(last, Exception):
            raise last
        return last
