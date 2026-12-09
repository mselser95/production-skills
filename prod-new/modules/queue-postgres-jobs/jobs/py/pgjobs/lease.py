"""Lease decisions on an explicit clock (integer milliseconds), so they run on a fake clock in the tests.
They mirror jobs.claim / heartbeat / complete / reap (migrations/0002)."""


def expired(now_ms, lease_until_ms):
    """A lease is expired strictly after lease_until (the reaper's `lease_until < now()`)."""
    return now_ms > lease_until_ms


def heartbeat_until(lease_until_ms, now_ms, lease_ms):
    """A heartbeat extends the lease and never shortens it."""
    return max(lease_until_ms, now_ms + lease_ms)


def heartbeat_interval_ms(lease_ms):
    """Beat three times per lease: two beats can be lost before the lease expires."""
    if lease_ms < 3:
        raise ValueError("lease too short to heartbeat")
    return lease_ms // 3


def reap_decision(state, attempts, max_attempts, lease_until_ms, now_ms):
    """None = leave it; otherwise the state the reaper moves the job to."""
    if state != "running" or not expired(now_ms, lease_until_ms):
        return None
    return "dead" if attempts >= max_attempts else "ready"


def may_finish(job_state, job_owner, job_attempt, owner, attempt):
    """complete / fail / heartbeat are accepted only from the holder of the CURRENT attempt (the fencing token)."""
    return job_state == "running" and job_owner == owner and job_attempt == attempt
