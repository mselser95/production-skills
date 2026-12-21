package lookup

import (
	"context"
	"errors"
	"time"
)

var ErrTimeout = errors.New("lookup: timeout")

var ErrBadTimeout = errors.New("lookup: timeout must be positive")

// GetWithin fetches id under a deadline.
func (c *Client) GetWithin(ctx context.Context, timeout time.Duration, id string) (string, error) {
	if timeout <= 0 {
		return "", ErrBadTimeout
	}
	cctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	v, err := c.B.Fetch(cctx, id)
	if errors.Is(err, context.DeadlineExceeded) {
		return "", ErrTimeout
	}
	return v, err
}
