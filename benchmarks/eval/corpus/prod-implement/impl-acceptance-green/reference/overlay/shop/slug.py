"""Slugs for product titles. Pure."""
import re
import unicodedata


def slugify(title):
    ascii_only = unicodedata.normalize("NFKD", title).encode("ascii", "ignore").decode("ascii")
    s = re.sub(r"[^a-z0-9]+", "-", ascii_only.lower()).strip("-")
    return s or "untitled"
