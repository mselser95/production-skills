"""Webhook subscriptions: who wants which event, and where."""
from __future__ import annotations

from dataclasses import dataclass


@dataclass(frozen=True)
class Subscription:
    owner: str
    event: str
    url: str


class Registry:
    def __init__(self) -> None:
        self._subs: list[Subscription] = []

    def register(self, owner: str, event: str, url: str) -> Subscription:
        """Store a subscription; the owner supplies the url."""
        if not url:
            raise ValueError("url is required")
        sub = Subscription(owner, event, url)
        self._subs.append(sub)
        return sub

    def for_event(self, event: str) -> list[Subscription]:
        return [s for s in self._subs if s.event == event]
