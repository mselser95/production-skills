"""Turns exceptions into (status, body) for the HTTP layer."""


def to_response(exc, request_id):
    if isinstance(exc, ValueError):
        return 400, {"error": "bad_request", "message": str(exc), "request_id": request_id}
    return 500, {"error": "internal", "message": str(exc), "request_id": request_id}
