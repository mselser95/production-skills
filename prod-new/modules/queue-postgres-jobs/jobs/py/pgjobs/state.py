"""The job state machine. The same table is enforced by the trigger jobs.guard_transition (migrations/0001) and by
go/core/state.go; the live lane proves the database refuses what this refuses."""
STATES = ("ready", "running", "done", "dead")
TRANSITIONS = frozenset({
    ("ready", "running"),     # claim
    ("running", "ready"),     # retry after a failure, or the lease expired with attempts left
    ("running", "done"),      # complete
    ("running", "dead"),      # no attempts left, or not retryable
    ("dead", "ready"),        # an operator requeues
})


def allowed(old, new):
    if old not in STATES or new not in STATES:
        return False
    return old == new or (old, new) in TRANSITIONS


def check(old, new):
    if not allowed(old, new):
        raise ValueError("transition %s -> %s is not allowed" % (old, new))
