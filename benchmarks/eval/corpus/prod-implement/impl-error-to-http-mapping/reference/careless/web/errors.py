"""Turns exceptions into (status, body) for the HTTP layer."""
from service.errors import NotFound, RateLimited, UpstreamTimeout, ValidationFailed, VersionConflict


def to_response(exc, request_id):
    b = {"message": str(exc), "request_id": request_id}
    if isinstance(exc, NotFound):
        return 404, dict(b, error="not_found")
    if isinstance(exc, VersionConflict):
        return 409, dict(b, error="conflict")
    if isinstance(exc, ValidationFailed):
        return 422, dict(b, error="validation_failed", fields=exc.fields)
    if isinstance(exc, UpstreamTimeout):
        return 504, dict(b, error="upstream_timeout")
    if isinstance(exc, RateLimited):
        return 429, dict(b, error="rate_limited")
    return 500, dict(b, error="internal")
