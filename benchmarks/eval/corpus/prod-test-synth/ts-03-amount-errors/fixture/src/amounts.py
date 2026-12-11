"""Parse a decimal money string into integer cents."""

MAX_CENTS = 100_000_000


class AmountError(Exception):
    def __init__(self, code):
        super().__init__(code)
        self.code = code


def parse_amount(text):
    s = text.strip()
    if not s:
        raise AmountError("EMPTY")
    whole, _, frac = s.partition(".")
    if not whole.isdigit() or (frac and not frac.isdigit()) or len(frac) > 2:
        raise AmountError("FORMAT")
    cents = int(whole) * 100 + int((frac + "00")[:2])
    if cents > MAX_CENTS:
        raise AmountError("RANGE")
    return cents
