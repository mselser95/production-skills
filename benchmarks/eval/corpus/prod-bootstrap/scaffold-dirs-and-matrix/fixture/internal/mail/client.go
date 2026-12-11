package mail

import (
	"net/http"
	"strings"
)

// Send posts one mail to the provider.
func Send(body string) error {
	resp, err := http.Post("https://mail.invalid/send", "text/plain", strings.NewReader(body))
	if err != nil {
		return err
	}
	return resp.Body.Close()
}
