package core

import "fmt"

var states = map[string]bool{"ready": true, "running": true, "done": true, "dead": true}

type transition struct{ from, to string }

// transitions mirrors the trigger jobs.guard_transition (migrations/0001) and jobs/py/pgjobs/state.py.
var transitions = map[transition]bool{
	{"ready", "running"}: true, // claim
	{"running", "ready"}: true, // retry, or the lease expired with attempts left
	{"running", "done"}:  true, // complete
	{"running", "dead"}:  true, // no attempts left, or not retryable
	{"dead", "ready"}:    true, // an operator requeues
}

func Allowed(from, to string) bool {
	if !states[from] || !states[to] {
		return false
	}
	return from == to || transitions[transition{from, to}]
}

func CheckTransition(from, to string) error {
	if !Allowed(from, to) {
		return fmt.Errorf("transition %s -> %s is not allowed", from, to)
	}
	return nil
}
