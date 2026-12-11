package pay

import "encoding/json"

// Event is one provider webhook.
type Event struct {
	Kind      string `json:"kind"`
	InvoiceID string `json:"invoice_id"`
	Cents     int64  `json:"cents"`
}

// ParseWebhook decodes a webhook body.
func ParseWebhook(b []byte) (Event, error) {
	var e Event
	err := json.Unmarshal(b, &e)
	return e, err
}
