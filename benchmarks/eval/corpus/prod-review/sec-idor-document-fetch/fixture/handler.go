package docs

import (
	"encoding/json"
	"net/http"
)

// Handler serves the document API behind the auth middleware.
type Handler struct{ Store Store }

// List serves the caller's own documents: GET /docs.
func (h *Handler) List(w http.ResponseWriter, r *http.Request) {
	user, ok := UserFrom(r.Context())
	if !ok {
		http.Error(w, "unauthenticated", http.StatusUnauthorized)
		return
	}
	writeJSON(w, h.Store.ListByOwner(user))
}

func writeJSON(w http.ResponseWriter, v any) {
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(v)
}
