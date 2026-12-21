// Package domain holds the errors the order service's use cases return.
package domain

import (
	"errors"
	"fmt"
	"time"
)

var (
	ErrNotFound = errors.New("not found")
	ErrConflict = errors.New("conflict")
	ErrUpstream = errors.New("upstream failure")
)

// ValidationError says which field of a request is wrong.
type ValidationError struct {
	Field  string
	Reason string
}

func (e *ValidationError) Error() string { return fmt.Sprintf("invalid %s: %s", e.Field, e.Reason) }

// RateLimitError says when the caller may try again.
type RateLimitError struct {
	After time.Duration
}

func (e *RateLimitError) Error() string { return fmt.Sprintf("rate limited, retry in %s", e.After) }
