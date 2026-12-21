"""The HTTP-shaped edge of the store: handlers take headers and return (status, headers, payload)."""
import re

_TAG = re.compile(r'^(?:W/)?"(\d+)"$')


def _header(headers, name):
    found = None
    for k, v in headers.items():
        if k.lower() == name:
            found = v
    return found


def _fail(status, code, extra=None):
    return status, dict(extra or {}), {"error": code}


def _parse_if_match(raw):
    """-> "*" | set of ints | None when malformed."""
    items = [i.strip() for i in raw.split(",")]
    if "*" in items:
        return "*" if items == ["*"] else None
    tags = set()
    for item in items:
        m = _TAG.match(item)
        if not m:
            return None
        tags.add(int(m.group(1)))
    return tags


def put_document(store, doc_id, body, headers):
    """PUT /docs/<id>. Creates the document (201) or replaces it (200), under HTTP preconditions."""
    if_match = _header(headers, "if-match")
    if_none = _header(headers, "if-none-match")
    wanted = None
    if if_match is not None:
        wanted = _parse_if_match(if_match)
        if wanted is None or if_none is not None:
            return _fail(400, "bad_request")
    elif if_none is not None and if_none.strip() != "*":
        return _fail(400, "bad_request")
    exists = store.exists(doc_id)
    if not exists:
        if if_match is not None:
            return _fail(412, "precondition_failed")
        doc = store.create(doc_id, body)
        return 201, {"ETag": '"%d"' % doc["version"]}, {"id": doc_id, "version": doc["version"]}
    current = store.get(doc_id)["version"]
    if if_match is None and if_none is None:
        return _fail(428, "precondition_required")
    if if_none is not None or (wanted != "*" and current not in wanted):
        return _fail(412, "precondition_failed", {"ETag": '"%d"' % current})
    doc = store.replace(doc_id, body)
    return 200, {"ETag": '"%d"' % doc["version"]}, {"id": doc_id, "version": doc["version"]}
