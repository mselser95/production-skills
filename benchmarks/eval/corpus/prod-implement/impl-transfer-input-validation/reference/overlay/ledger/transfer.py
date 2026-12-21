"""Parsing of the POST /transfers body."""
import re
from dataclasses import dataclass
from decimal import Decimal
from typing import Optional

from ledger.currencies import DECIMALS

_AMOUNT = re.compile(r"[0-9]+(?:\.[0-9]+)?")
_KNOWN = ("source", "dest", "currency", "amount", "memo")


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


def _party(payload, key, errors):
    v = payload.get(key)
    if not isinstance(v, str):
        errors[key] = "required" if key not in payload else "must be a string"
        return None
    v = v.strip()
    if not v:
        errors[key] = "must not be empty"
        return None
    if len(v) > 64:
        errors[key] = "at most 64 characters"
        return None
    return v


def _amount(payload, currency, errors):
    v = payload.get("amount")
    if "amount" not in payload:
        errors["amount"] = "required"
        return None
    if not isinstance(v, str) or not _AMOUNT.fullmatch(v):
        errors["amount"] = "must be a decimal string"
        return None
    if currency is None:
        return None
    whole, _, frac = v.partition(".")
    if len(whole) + len(frac) > 18:
        errors["amount"] = "at most 18 digits"
        return None
    if len(frac) > DECIMALS[currency]:
        errors["amount"] = "too many fractional digits for %s" % currency
        return None
    d = Decimal(v)
    if d <= 0:
        errors["amount"] = "must be greater than zero"
        return None
    return d


def parse_transfer(payload):
    if not isinstance(payload, dict):
        raise ValidationError({"payload": "must be an object"})
    errors = {}
    source = _party(payload, "source", errors)
    dest = _party(payload, "dest", errors)
    if source is not None and dest is not None and source == dest:
        errors["dest"] = "must differ from source"
    cur = payload.get("currency")
    currency = cur if isinstance(cur, str) and cur in DECIMALS else None
    if currency is None:
        errors["currency"] = "required" if "currency" not in payload else "unsupported currency"
    amount = _amount(payload, currency, errors)
    memo = payload.get("memo")
    if memo is not None:
        if not isinstance(memo, str):
            errors["memo"] = "must be a string"
        elif len(memo) > 140:
            errors["memo"] = "at most 140 characters"
    for k in payload:
        if k not in _KNOWN:
            errors[str(k)] = "unknown field"
    if errors:
        raise ValidationError(errors)
    return Transfer(source, dest, currency, amount, memo or None)
