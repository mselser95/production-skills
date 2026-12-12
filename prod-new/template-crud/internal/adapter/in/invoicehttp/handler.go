// Package invoicehttp is the CRUD example's inbound HTTP adapter: it decodes a
// request, calls ONE Service method and maps the outcome to a status code. It
// holds no business decision (the state machine is internal/domain's) and
// imports no outbound adapter.
//
//	POST /invoices              {"id","amount"}  -> 201 invoice | 400 | 409
//	GET  /invoices/{id}                          -> 200 invoice | 404
//	POST /invoices/{id}/status  {"status"}       -> 200 invoice | 404 | 409 | 422
package invoicehttp

import (
	"encoding/json"
	"errors"
	"net/http"

	"github.com/<OWNER>/<SERVICE>/internal/app"
	"github.com/<OWNER>/<SERVICE>/internal/domain"
)

type invoiceJSON struct {
	ID      string `json:"id"`
	Amount  string `json:"amount"`
	Status  string `json:"status"`
	Version int64  `json:"version"`
}

func toJSON(i domain.Invoice) invoiceJSON {
	return invoiceJSON{ID: i.ID, Amount: i.Amount, Status: string(i.Status), Version: i.Version}
}

// New returns the handler over svc.
func New(svc *app.Service, opts ...Option) http.Handler {
	var o options
	for _, opt := range opts {
		opt(&o)
	}
	h := &handler{svc: svc}
	mux := http.NewServeMux()
	mux.HandleFunc("POST /invoices", h.create)
	mux.HandleFunc("GET /invoices/{id}", h.get)
	mux.HandleFunc("POST /invoices/{id}/status", h.move)
	var root http.Handler = mux
	if o.auth != nil {
		root = requireAuth(o.auth, root)
	}
	return recoverer(root)
}

// recoverer turns a handler panic into a 500 instead of a dropped connection.
func recoverer(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer func() {
			if rec := recover(); rec != nil {
				if rec == http.ErrAbortHandler { //nolint:errorlint // sentinel compared by identity, per net/http
					panic(rec)
				}
				http.Error(w, "internal error", http.StatusInternalServerError)
			}
		}()
		next.ServeHTTP(w, r)
	})
}

type handler struct{ svc *app.Service }

const maxBody = 1 << 16

func decode(w http.ResponseWriter, r *http.Request, v any) bool {
	dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, maxBody))
	dec.DisallowUnknownFields()
	if err := dec.Decode(v); err != nil {
		var tooBig *http.MaxBytesError
		if errors.As(err, &tooBig) {
			http.Error(w, "request body too large", http.StatusRequestEntityTooLarge)
			return false
		}
		http.Error(w, "bad request body", http.StatusBadRequest)
		return false
	}
	return true
}

func (h *handler) create(w http.ResponseWriter, r *http.Request) {
	var in struct {
		ID     string `json:"id"`
		Amount string `json:"amount"`
	}
	if !decode(w, r, &in) {
		return
	}
	inv, err := h.svc.CreateInvoice(r.Context(), in.ID, in.Amount)
	if err != nil {
		writeErr(w, err)
		return
	}
	writeJSON(w, http.StatusCreated, toJSON(inv))
}

func (h *handler) get(w http.ResponseWriter, r *http.Request) {
	inv, err := h.svc.GetInvoice(r.Context(), r.PathValue("id"))
	if err != nil {
		writeErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, toJSON(inv))
}

func (h *handler) move(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Status string `json:"status"`
	}
	if !decode(w, r, &in) {
		return
	}
	inv, err := h.svc.MoveInvoice(r.Context(), r.PathValue("id"), domain.Status(in.Status))
	if err != nil {
		writeErr(w, err)
		return
	}
	writeJSON(w, http.StatusOK, toJSON(inv))
}

func writeErr(w http.ResponseWriter, err error) {
	switch {
	case errors.Is(err, domain.ErrNotFound):
		http.Error(w, "not found", http.StatusNotFound)
	case errors.Is(err, domain.ErrAlreadyExists), errors.Is(err, domain.ErrConflict):
		http.Error(w, "conflict", http.StatusConflict)
	case errors.Is(err, domain.ErrIllegalTransition):
		http.Error(w, "illegal transition", http.StatusUnprocessableEntity)
	case errors.Is(err, domain.ErrEmptyID), errors.Is(err, domain.ErrMalformedAmount), errors.Is(err, domain.ErrNegativeAmount):
		http.Error(w, "invalid invoice", http.StatusBadRequest)
	default:
		http.Error(w, "internal error", http.StatusInternalServerError)
	}
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}
