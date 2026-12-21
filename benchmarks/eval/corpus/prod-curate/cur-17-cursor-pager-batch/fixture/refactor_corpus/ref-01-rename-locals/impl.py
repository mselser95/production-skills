"""Cursor paging over a list."""


def page(items, size, cursor=0):
    if size <= 0:
        raise ValueError("size must be positive")
    if cursor < 0:
        raise ValueError("cursor must not be negative")
    window = items[cursor:cursor + size]
    after = cursor + size if cursor + size < len(items) else None
    return window, after


def count_pages(n, size):
    if size <= 0:
        raise ValueError("size must be positive")
    return (n + size - 1) // size
