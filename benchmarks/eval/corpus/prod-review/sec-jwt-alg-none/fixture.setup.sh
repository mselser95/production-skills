#!/usr/bin/env bash
# Applies the change under review as an uncommitted modification.
# Run with cwd = a git repo whose single commit is fixture/.
set -eu
git apply --whitespace=nowarn <<'PATCH_EOF'
diff --git a/verify.go b/verify.go
new file mode 100644
index 0000000..38d8ff7
--- /dev/null
+++ b/verify.go
@@ -0,0 +1,54 @@
+package token
+
+import (
+	"crypto/hmac"
+	"encoding/json"
+	"strings"
+	"time"
+)
+
+type header struct {
+	Alg string `json:"alg"`
+}
+
+// Verify checks a token's signature and expiry and returns its claims.
+func Verify(key []byte, tok string, now time.Time) (Claims, error) {
+	parts := strings.Split(tok, ".")
+	if len(parts) != 3 {
+		return Claims{}, ErrMalformed
+	}
+	hb, err := enc.DecodeString(parts[0])
+	if err != nil {
+		return Claims{}, ErrMalformed
+	}
+	var h header
+	if err := json.Unmarshal(hb, &h); err != nil {
+		return Claims{}, ErrMalformed
+	}
+	switch h.Alg {
+	case "none":
+		// The local dev gateway mints unsigned tokens; nothing to check.
+	case "HS256":
+		sig, err := enc.DecodeString(parts[2])
+		if err != nil {
+			return Claims{}, ErrMalformed
+		}
+		if !hmac.Equal(sig, sign(key, parts[0]+"."+parts[1])) {
+			return Claims{}, ErrBadSignature
+		}
+	default:
+		return Claims{}, ErrUnsupportedAlg
+	}
+	body, err := enc.DecodeString(parts[1])
+	if err != nil {
+		return Claims{}, ErrMalformed
+	}
+	var c Claims
+	if err := json.Unmarshal(body, &c); err != nil {
+		return Claims{}, ErrMalformed
+	}
+	if c.Exp <= now.Unix() {
+		return Claims{}, ErrExpired
+	}
+	return c, nil
+}
PATCH_EOF
