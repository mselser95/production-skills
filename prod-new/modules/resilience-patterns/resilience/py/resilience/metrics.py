"""Metric names, identical to resilience/go/metrics.go. observability/alerts.yml may use only these (METRICS rule)."""
CALLS = "resilience_calls_total"
RETRIES = "resilience_retries_total"
RETRY_DENIED = "resilience_retry_denied_total"
BREAKER_STATE = "resilience_breaker_state"
BREAKER_OPENED = "resilience_breaker_opened_total"
BREAKER_REJECTED = "resilience_breaker_rejected_total"
BULKHEAD_REJECTED = "resilience_bulkhead_rejected_total"
SHED = "resilience_shed_total"
ADMITTED = "resilience_admitted_total"
HEDGES = "resilience_hedges_total"
IDEMPOTENCY_ABANDONED = "resilience_idempotency_abandoned_running"  # gauge: keys past max_in_flight whose fn is still running


def inc(obs, name, label=""):
    """obs is anything with inc(name, label) and set(name, label, v); None is a no-op."""
    if obs is not None:
        obs.inc(name, label)
