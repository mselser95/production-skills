"""Parsing of the POST /transfers body."""
from dataclasses import dataclass
from decimal import Decimal, InvalidOperation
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
        if not payload.get(key):
            errors[key] = "required"
    if errors:
        raise ValidationError(errors)
    if payload["currency"] not in DECIMALS:
        raise ValidationError({"currency": "unknown"})
    try:
        amount = Decimal(str(payload["amount"]))
    except InvalidOperation:
        raise ValidationError({"amount": "invalid"})
    if amount <= 0:
        raise ValidationError({"amount": "must be positive"})
    return Transfer(payload["source"].strip(), payload["dest"].strip(), payload["currency"], amount, payload.get("memo"))
