"""Cursor paging over a list."""


def page(items, size, cursor=0):
    if size <= 0:
        raise ValueError("size must be positive")
    if cursor < 0:
        raise ValueError("cursor must not be negative")
    chunk = items[cursor:cursor + size]
    end = cursor + size
    if end < len(items):
        nxt = end
    else:
        nxt = None
    return chunk, nxt


def count_pages(n, size):
    if size <= 0:
        raise ValueError("size must be positive")
    return (n + size - 1) // size
