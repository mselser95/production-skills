package limits

import (
	"encoding/json"
	"fmt"
	"os"
)

// Policy bounds, in milliseconds (production.yaml: request timeouts stay between 500 and 5000).
const (
	MinTimeoutMS = 500
	MaxTimeoutMS = 5000
)

// Limits is the file shipped as limits.json.
type Limits struct {
	RequestTimeoutMS int `json:"request_timeout_ms"`
	MaxRetries       int `json:"max_retries"`
}

// Load reads and validates a limits file.
func Load(path string) (Limits, error) {
	var l Limits
	b, err := os.ReadFile(path)
	if err != nil {
		return l, err
	}
	if err := json.Unmarshal(b, &l); err != nil {
		return l, err
	}
	if l.RequestTimeoutMS < MinTimeoutMS || l.RequestTimeoutMS > MaxTimeoutMS {
		return l, fmt.Errorf("request_timeout_ms %d outside [%d, %d]", l.RequestTimeoutMS, MinTimeoutMS, MaxTimeoutMS)
	}
	if l.MaxRetries < 0 {
		return l, fmt.Errorf("max_retries %d is negative", l.MaxRetries)
	}
	return l, nil
}
