// Package token issues and checks the service's signed bearer tokens
// (compact JWS, HS256, base64url without padding).
package token

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
)

// Claims is the payload of a token.
type Claims struct {
	Sub string `json:"sub"`
	Exp int64  `json:"exp"` // unix seconds
}

var (
	// ErrMalformed means the token is not three dot-separated segments of valid base64url JSON.
	ErrMalformed = errors.New("token: malformed")
	// ErrBadSignature means the signature does not match.
	ErrBadSignature = errors.New("token: bad signature")
	// ErrUnsupportedAlg means the header names an algorithm the service does not use.
	ErrUnsupportedAlg = errors.New("token: unsupported alg")
	// ErrExpired means the token's exp is not in the future.
	ErrExpired = errors.New("token: expired")
)

var enc = base64.RawURLEncoding

func sign(key []byte, signingInput string) []byte {
	m := hmac.New(sha256.New, key)
	m.Write([]byte(signingInput))
	return m.Sum(nil)
}

// Issue returns a signed token for c.
func Issue(key []byte, c Claims) (string, error) {
	body, err := json.Marshal(c)
	if err != nil {
		return "", err
	}
	in := enc.EncodeToString([]byte(`{"alg":"HS256","typ":"JWT"}`)) + "." + enc.EncodeToString(body)
	return in + "." + enc.EncodeToString(sign(key, in)), nil
}
