package catalog

import (
	"encoding/json"
	"net/http"
)

// ListHandler serves the catalogue. It emits no trace span and no metric.
func ListHandler(w http.ResponseWriter, r *http.Request) {
	_ = json.NewEncoder(w).Encode(Items())
}
