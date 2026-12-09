package core

import "errors"

// Expired: a lease is expired strictly after leaseUntil (the reaper's `lease_until < now()`). Times are integer milliseconds.
func Expired(nowMs, leaseUntilMs int64) bool { return nowMs > leaseUntilMs }

// HeartbeatUntil extends a lease and never shortens it.
func HeartbeatUntil(leaseUntilMs, nowMs, leaseMs int64) int64 {
	if n := nowMs + leaseMs; n > leaseUntilMs {
		return n
	}
	return leaseUntilMs
}

// HeartbeatIntervalMs beats three times per lease: two beats can be lost before the lease expires.
func HeartbeatIntervalMs(leaseMs int64) (int64, error) {
	if leaseMs < 3 {
		return 0, errors.New("lease too short to heartbeat")
	}
	return leaseMs / 3, nil
}

// ReapDecision returns "" (leave it) or the state the reaper moves the job to.
func ReapDecision(state string, attempts, maxAttempts int, leaseUntilMs, nowMs int64) string {
	if state != "running" || !Expired(nowMs, leaseUntilMs) {
		return ""
	}
	if attempts >= maxAttempts {
		return "dead"
	}
	return "ready"
}

// MayFinish: complete / fail / heartbeat are accepted only from the holder of the CURRENT attempt (the fencing token).
func MayFinish(jobState, jobOwner string, jobAttempt int, owner string, attempt int) bool {
	return jobState == "running" && jobOwner == owner && jobAttempt == attempt
}
