# Root cause

The client certificate expired at midnight. Every TLS handshake then failed, and the dial helper answered a handshake error by dialling the same address again without TLS, logging only at debug level. Messages kept flowing, so no error rate moved, and for six hours they left in plaintext. Fix merged: a failed handshake is an error, counted, and the send is refused. Nothing counted fallbacks or certificate age, and the expiry alert covered only the server certificate.
