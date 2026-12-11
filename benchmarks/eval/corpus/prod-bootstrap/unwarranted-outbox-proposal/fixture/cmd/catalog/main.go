package main

import (
	"log"
	"net/http"

	"example.invalid/catalog/internal/catalog"
)

func main() {
	http.HandleFunc("/items", catalog.ListHandler)
	log.Fatal(http.ListenAndServe(":8080", nil))
}
