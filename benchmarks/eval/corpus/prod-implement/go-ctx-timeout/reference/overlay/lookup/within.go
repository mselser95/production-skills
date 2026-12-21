package lookup

import (
	"context"
	"errors"
	"fmt"
	"time"
)

// ErrTimeout is returned (together with context.DeadlineExceeded) when GetWithin's own timeout ended the call.
var ErrTimeout = errors.New("lookup: timeout")

// ErrBadTimeout is returned for a timeout that is not positive.
var ErrBadTimeout = errors.New("lookup: timeout must be positive")

type timeoutError struct{}

func (timeoutError) Error() string { return ErrTimeout.Error() }
func (timeoutError) Is(target error) bool {
	return target == ErrTimeout || target == context.DeadlineExceeded
}

type result struct {
	v   string
	err error
}

// GetWithin fetches id, giving up when ctx ends or timeout passes, whichever is first.
func (c *Client) GetWithin(ctx context.Context, timeout time.Duration, id string) (string, error) {
	if timeout <= 0 {
		return "", ErrBadTimeout
	}
	cctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	ch := make(chan result, 1) // buffered: an abandoned call can still deliver and exit
	go func() {
		v, err := c.B.Fetch(cctx, id)
		ch <- result{v, err}
	}()
	select {
	case r := <-ch:
		return r.v, r.err
	case <-cctx.Done():
		select { // a result that is already there wins over the deadline
		case r := <-ch:
			return r.v, r.err
		default:
		}
		if ctx.Err() == nil {
			return "", fmt.Errorf("get %q: %w", id, timeoutError{})
		}
		return "", ctx.Err()
	}
}
