"""Exceptions the service layer raises."""


class ServiceError(Exception):
    def __init__(self, message=""):
        super().__init__(message)
        self.message = message


class NotFound(ServiceError):
    pass


class VersionConflict(ServiceError):
    def __init__(self, current_version, message="version conflict"):
        super().__init__(message)
        self.current_version = current_version


class ValidationFailed(ServiceError):
    def __init__(self, fields, message="validation failed"):
        super().__init__(message)
        self.fields = fields


class UpstreamTimeout(ServiceError):
    pass


class RateLimited(ServiceError):
    def __init__(self, retry_after, message="rate limited"):
        super().__init__(message)
        self.retry_after = retry_after
