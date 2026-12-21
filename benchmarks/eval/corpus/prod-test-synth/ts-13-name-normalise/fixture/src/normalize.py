"""Display name to lookup key."""
import unicodedata

_ZERO_WIDTH = dict.fromkeys(map(ord, "\u200b\u2060\ufeff"))


def normalize_name(s):
    if not isinstance(s, str):
        raise TypeError("str required")
    s = unicodedata.normalize("NFKC", s)
    s = s.translate(_ZERO_WIDTH)
    s = s.casefold()
    return " ".join(s.split())
