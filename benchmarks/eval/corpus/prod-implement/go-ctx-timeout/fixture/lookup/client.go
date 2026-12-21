// Package lookup reads records from a backend.
package lookup

import "context"

// Backend is one remote store.
type Backend interface {
	Fetch(ctx context.Context, id string) (string, error)
}

// Client reads through a Backend.
type Client struct {
	B Backend
}

// Get fetches id with no deadline and no way to stop it.
func (c *Client) Get(id string) (string, error) {
	return c.B.Fetch(context.Background(), id)
}
