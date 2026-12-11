package queue

import "example.invalid/notifier/internal/mail"

// Run consumes order events until the channel closes.
func Run(in <-chan []byte) {
	for msg := range in {
		_ = mail.Send(string(msg))
	}
}
