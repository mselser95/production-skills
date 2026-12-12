package invoicehttp

import (
	"crypto/sha256"
	"crypto/subtle"
	"errors"
	"net/http"
	"os"
	"strings"
)

// Authenticator decides whether a request may reach the invoice API. It is the
// consumer-side port: the handler knows nothing about HOW a caller proves
// itself (bearer token, mTLS-terminating proxy header, JWT...). It answers
// authentication only -- "is this a known caller" -- never authorization
// ("may this caller touch THIS invoice"), which is a per-service decision the
// template cannot make for you (see README, "Authorization is owed").
type Authenticator interface {
	Authenticate(r *http.Request) bool
}

// Option configures New.
type Option func(*options)

type options struct{ auth Authenticator }

// WithAuthenticator puts a in front of every route; a request it refuses gets
// 401 and never reaches the service. Without this option the handler is open:
// the composition root refuses to bind a non-loopback address that way.
func WithAuthenticator(a Authenticator) Option {
	return func(o *options) { o.auth = a }
}

// MinTokenLen is the shortest bearer token the shipped authenticator accepts.
const MinTokenLen = 16

// ErrBadToken is returned for an unusable token (empty or too short). It never
// carries the token itself.
var ErrBadToken = errors.New("invoicehttp: bearer token is empty or shorter than the minimum length")

// ErrNoTokens means a token source was configured but yielded no token.
var ErrNoTokens = errors.New("invoicehttp: no bearer tokens configured")

// BearerTokens is the shipped Authenticator: a static set of bearer tokens.
type BearerTokens struct{ tokens []string }

// Equal is the ONE credential comparison in this package: both sides are
// hashed to fixed-length SHA-256 digests first (so length never leaks), then
// compared with crypto/subtle. auth_fitness_test.go fails the build if any
// other comparison touches a credential or if this body stops hashing first.
func Equal(a, b string) bool {
	da := sha256.Sum256([]byte(a))
	db := sha256.Sum256([]byte(b))
	return subtle.ConstantTimeCompare(da[:], db[:]) == 1
}

// NewBearerTokens builds the authenticator. Every comparison goes through
// Equal (digest both sides, then constant-time compare).
func NewBearerTokens(tokens []string) (*BearerTokens, error) {
	b := &BearerTokens{}
	for _, t := range tokens {
		t = strings.TrimSpace(t)
		if t == "" {
			continue
		}
		if len(t) < MinTokenLen {
			return nil, ErrBadToken
		}
		b.tokens = append(b.tokens, t)
	}
	if len(b.tokens) == 0 {
		return nil, ErrNoTokens
	}
	return b, nil
}

// ParseTokens splits a comma- or newline-separated token list.
func ParseTokens(s string) []string {
	return strings.FieldsFunc(s, func(r rune) bool { return r == ',' || r == '\n' || r == '\r' })
}

// TokensFromFile reads a token list from path (one per line or comma-separated).
// The error never includes file content.
func TokensFromFile(path string) ([]string, error) {
	raw, err := os.ReadFile(path) //nolint:gosec // operator-supplied path
	if err != nil {
		return nil, errors.New("invoicehttp: cannot read the token file")
	}
	return ParseTokens(string(raw)), nil
}

// Authenticate accepts "Authorization: Bearer <token>" for a configured token.
// Every configured token is compared (no early exit on the first match).
func (b *BearerTokens) Authenticate(r *http.Request) bool {
	h := r.Header.Get("Authorization")
	const prefix = "Bearer "
	if len(h) <= len(prefix) || !strings.HasPrefix(strings.ToLower(h[:len(prefix)]), "bearer ") {
		return false
	}
	presented := h[len(prefix):]
	ok := false
	for _, t := range b.tokens {
		if Equal(presented, t) {
			ok = true
		}
	}
	return ok
}

func requireAuth(a Authenticator, next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !a.Authenticate(r) {
			w.Header().Set("WWW-Authenticate", `Bearer realm="invoices"`)
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		next.ServeHTTP(w, r)
	})
}
