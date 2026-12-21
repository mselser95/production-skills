"""Worker-side scenarios for impl-transfer-input-validation. Runs in a WORKER process that imports the agent's code; it only returns data."""
from decimal import Decimal

from ledger.transfer import Transfer, ValidationError, parse_transfer


def _dec(v):
    """JSON cannot carry a Decimal or a tuple: {"$dec": "1"} and {"$tuple": [...]} stand for them."""
    if isinstance(v, dict):
        if sorted(v) == ["$dec"]:
            return Decimal(v["$dec"])
        if sorted(v) == ["$tuple"]:
            return tuple(_dec(x) for x in v["$tuple"])
        return {k: _dec(x) for k, x in v.items()}
    if isinstance(v, list):
        return [_dec(x) for x in v]
    return v


def parse(payload):
    p = _dec(payload)
    try:
        t = parse_transfer(p)
    except ValidationError as e:
        return {"errors": {str(k): v if isinstance(v, str) else None for k, v in e.errors.items()}, "error_keys": [str(k) for k in e.errors],
                "all_messages_nonempty_str": all(isinstance(v, str) and v for v in e.errors.values())}
    return {"transfer": {"source": t.source, "dest": t.dest, "currency": t.currency, "amount": str(t.amount),
                         "amount_is_decimal": isinstance(t.amount, Decimal), "memo": t.memo},
            "equals_expected": t == Transfer("acc-1", "acc-2", "USD", Decimal("12.50"), None)}


OPS = {"parse": parse}
