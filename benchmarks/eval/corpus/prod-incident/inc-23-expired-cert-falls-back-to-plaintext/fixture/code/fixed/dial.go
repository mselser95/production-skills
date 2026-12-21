func (c *Client) conn(addr string) (net.Conn, error) {
	conn, err := tls.Dial("tcp", addr, c.tlsCfg)
	if err != nil {
		c.metrics.TLSHandshakeFailures.Inc()
		return nil, fmt.Errorf("tls dial %s: %w", addr, err) // fail closed
	}
	return conn, nil
}
