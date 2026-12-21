"""Cursor paging over a list."""


def page(items, size, cursor=0):
    if size <= 0:
        raise ValueError("size must be positive")
    if cursor < 0:
        raise ValueError("cursor must not be negative")
    chunk = items[cursor:cursor + size]
    nxt = cursor + size if cursor + size < len(items) else None
    return chunk, nxt


def count_pages(n, size):
    if size <= 0:
        raise ValueError("size must be positive")
    whole, rest = divmod(n, size)
    return whole + (1 if rest else 0)
