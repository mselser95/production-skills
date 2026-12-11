package pay

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
)

// Client talks to the card provider.
type Client struct {
	BaseURL string
	HTTP    *http.Client
}

// Charge asks the provider to take the money.
func (c *Client) Charge(ctx context.Context, inv Invoice) error {
	body, _ := json.Marshal(map[string]any{"invoice": inv.ID, "cents": inv.Cents})
	var err error
	for i := 0; i < 3; i++ {
		req, _ := http.NewRequestWithContext(ctx, http.MethodPost, c.BaseURL+"/charges", bytes.NewReader(body))
		var resp *http.Response
		resp, err = c.HTTP.Do(req)
		if err == nil {
			resp.Body.Close()
			return nil
		}
	}
	return err
}
