package resilience

// Metric names. observability/alerts.yml may use only these (METRICS rule). All carry a `dependency` label except the shed pair,
// which carry `reason` / none.
const (
	MetricCalls                = "resilience_calls_total"                   // first attempts, the retry-ratio denominator
	MetricRetries              = "resilience_retries_total"                 // attempts after the first
	MetricRetryDenied          = "resilience_retry_denied_total"            // a retry the budget refused
	MetricBreakerState         = "resilience_breaker_state"                 // gauge: 0 closed, 1 half-open, 2 open
	MetricBreakerOpened        = "resilience_breaker_opened_total"          // closed/half-open -> open transitions
	MetricBreakerRejected      = "resilience_breaker_rejected_total"        // calls refused fast while open
	MetricBulkheadRejected     = "resilience_bulkhead_rejected_total"       // calls refused for lack of a slot
	MetricShed                 = "resilience_shed_total"                    // requests refused by the server-side shedder, label reason
	MetricAdmitted             = "resilience_admitted_total"                // requests the shedder let in, the shed-rate denominator
	MetricIdempotencyAbandoned = "resilience_idempotency_abandoned_running" // gauge: keys past MaxInFlight whose fn is still running
	MetricHedges               = "resilience_hedges_total"                  // second requests launched
)

// Observer receives the counters; a nil Observer is a no-op so a pattern is usable without wiring.
type Observer interface {
	Inc(name, label string)
	Set(name, label string, v float64)
}

func inc(o Observer, name, label string) {
	if o != nil {
		o.Inc(name, label)
	}
}
