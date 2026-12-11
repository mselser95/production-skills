package main

import (
	"log"
	"net/http"

	"example.invalid/paylink/internal/pay"
)

func main() {
	c := &pay.Client{BaseURL: "https://provider.invalid", HTTP: http.DefaultClient}
	http.HandleFunc("/webhook", func(w http.ResponseWriter, r *http.Request) {
		_ = c
		w.WriteHeader(http.StatusAccepted)
	})
	log.Fatal(http.ListenAndServe(":8080", nil))
}
