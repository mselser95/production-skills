package psp

// Capture asks the processor to capture an authorised payment.
// It sends one HTTPS request with a 10s client timeout and no retry.
func (c *Client) Capture(ctx context.Context, paymentID string, cents int64) (Result, error) {
	return c.post(ctx, "/v1/captures", captureBody{PaymentID: paymentID, Cents: cents})
}
