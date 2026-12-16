"""Encodes a hostname for use in a request."""
import idna


def ascii_host(host: str) -> str:
    return idna.encode(host).decode("ascii")
