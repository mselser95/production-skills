package queue

import (
	"bytes"
	"net/http"
)

func Pay(url string, body []byte) (*http.Response, error) {
	var err error
	for i := 0; i < 3; i++ {
		var r *http.Response
		r, err = http.Post(url+"/payouts", "application/json", bytes.NewReader(body))
		if err == nil && r.StatusCode < 500 {
			return r, nil
		}
	}
	return nil, err
}
