// Package api turns use-case errors into HTTP problem bodies.
package api

import (
	"example.com/orders/domain"
)

// Problem is what the HTTP layer writes for a failed request.
type Problem struct {
	Status     int    // HTTP status
	Code       string // stable machine-readable code
	Message    string // safe to show to the client
	RetryAfter int    // seconds; 0 means no Retry-After header
}

// MapError decides the Problem for err.
func MapError(err error) Problem {
	switch err {
	case nil:
		return Problem{Status: 200, Code: "ok"}
	case domain.ErrNotFound:
		return Problem{Status: 404, Code: "not_found", Message: "resource not found"}
	case domain.ErrConflict:
		return Problem{Status: 409, Code: "conflict", Message: "conflict"}
	}
	return Problem{Status: 500, Code: "internal", Message: err.Error()}
}
