func (c *Client) conn(addr string) (net.Conn, error) {
	conn, err := tls.Dial("tcp", addr, c.tlsCfg)
	if err != nil {
		c.log.Debugf("tls dial failed: %v, retrying plain", err) // debug level only
		return net.Dial("tcp", addr)
	}
	return conn, nil
}
