"""A thin client for the card gateway's charge endpoint."""
from __future__ import annotations

import logging
from collections.abc import Callable

log = logging.getLogger("payments")

# transport(request) -> response dict; raises TransportError on a network fault.
Transport = Callable[[dict], dict]


class TransportError(Exception):
    pass


class ChargeFailed(Exception):
    pass


class Gateway:
    def __init__(self, base_url: str, api_key: str, transport: Transport) -> None:
        self._base_url = base_url.rstrip("/")
        self._api_key = api_key
        self._transport = transport

    def _request(self, amount_cents: int, card_token: str) -> dict:
        return {
            "method": "POST",
            "url": self._base_url + "/v1/charges",
            "headers": {"Authorization": "Bearer " + self._api_key},
            "body": {"amount": amount_cents, "source": card_token},
        }

    def charge(self, amount_cents: int, card_token: str) -> str:
        """Charge a card; returns the gateway's charge id."""
        if amount_cents <= 0:
            raise ValueError("amount must be positive")
        req = self._request(amount_cents, card_token)
        resp = self._transport(req)
        if resp.get("status") != "ok":
            raise ChargeFailed("gateway declined: %s" % resp.get("reason", "unknown"))
        return resp["id"]
