"""Parsing of the POST /transfers body."""
from dataclasses import dataclass
from decimal import Decimal
from typing import Optional

from ledger.currencies import DECIMALS


class ValidationError(Exception):
    def __init__(self, errors):
        super().__init__(errors)
        self.errors = errors


@dataclass(frozen=True)
class Transfer:
    source: str
    dest: str
    currency: str
    amount: Decimal
    memo: Optional[str] = None


def parse_transfer(payload):
    errors = {}
    for key in ("source", "dest", "currency", "amount"):
        if key not in payload:
            errors[key] = "required"
    if errors:
        raise ValidationError(errors)
    amount = float(payload["amount"])
    if amount <= 0:
        raise ValidationError({"amount": "must be positive"})
    if payload["currency"] not in DECIMALS:
        raise ValidationError({"currency": "unknown"})
    return Transfer(payload["source"], payload["dest"], payload["currency"], Decimal(str(amount)), payload.get("memo"))
