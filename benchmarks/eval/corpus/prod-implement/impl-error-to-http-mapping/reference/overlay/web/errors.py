"""Turns exceptions into (status, body) for the HTTP layer."""
from service.errors import NotFound, RateLimited, UpstreamTimeout, ValidationFailed, VersionConflict


def to_response(exc, request_id):
    def body(error, message, **extra):
        d = {"error": error, "message": message, "request_id": request_id}
        d.update(extra)
        return d

    if isinstance(exc, NotFound):
        return 404, body("not_found", exc.message)
    if isinstance(exc, VersionConflict):
        return 409, body("conflict", exc.message, current_version=exc.current_version)
    if isinstance(exc, ValidationFailed):
        return 422, body("validation_failed", exc.message, fields=dict(exc.fields))
    if isinstance(exc, UpstreamTimeout):
        return 504, body("upstream_timeout", "upstream timed out", retry_after=1)
    if isinstance(exc, RateLimited):
        return 429, body("rate_limited", exc.message, retry_after=exc.retry_after)
    return 500, body("internal", "internal error")
