package architecture

import (
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// requiredServerFields are the http.Server fields every server literal in
// non-test code must set. net/http gives each a zero value that means "no
// limit": a slow-header client (Slowloris), an idle keep-alive, or an
// oversized header block then pins a connection and its memory forever.
// ReadTimeout/WriteTimeout are deliberately NOT required here: the pprof
// listener streams a 30s+ profile and a blanket WriteTimeout would cut it.
var requiredServerFields = []string{"ReadHeaderTimeout", "IdleTimeout", "MaxHeaderBytes"}

// bareServeFuncs are the package-level helpers that build a default,
// limit-free http.Server internally and so cannot be configured.
var bareServeFuncs = map[string]bool{
	"ListenAndServe": true, "ListenAndServeTLS": true, "Serve": true, "ServeTLS": true,
}

// httpServerViolations parses one source file and reports every bare
// http.ListenAndServe-style call and every http.Server literal missing a
// required field.
func httpServerViolations(fset *token.FileSet, file *ast.File) []string {
	var out []string
	ast.Inspect(file, func(n ast.Node) bool {
		switch x := n.(type) {
		case *ast.CallExpr:
			if sel, ok := x.Fun.(*ast.SelectorExpr); ok && isHTTPIdent(sel.X) && bareServeFuncs[sel.Sel.Name] {
				out = append(out, fmt.Sprintf("%s: bare http.%s has no timeouts; build an http.Server",
					fset.Position(x.Pos()), sel.Sel.Name))
			}
		case *ast.CompositeLit:
			sel, ok := x.Type.(*ast.SelectorExpr)
			if !ok || !isHTTPIdent(sel.X) || sel.Sel.Name != "Server" {
				return true
			}
			set := map[string]bool{}
			for _, el := range x.Elts {
				if kv, ok := el.(*ast.KeyValueExpr); ok {
					if id, ok := kv.Key.(*ast.Ident); ok {
						set[id.Name] = true
					}
				}
			}
			for _, f := range requiredServerFields {
				if !set[f] {
					out = append(out, fmt.Sprintf("%s: http.Server literal does not set %s", fset.Position(x.Pos()), f))
				}
			}
		}
		return true
	})
	return out
}

func isHTTPIdent(e ast.Expr) bool {
	id, ok := e.(*ast.Ident)
	return ok && id.Name == "http"
}

// provenance: derived
// verifies: secure HTTP server defaults (every http.Server in non-test code
// sets ReadHeaderTimeout, IdleTimeout and MaxHeaderBytes; no bare
// http.ListenAndServe)
func TestHTTPServers_HaveTimeoutsAndHeaderLimit(t *testing.T) {
	t.Parallel()
	root := architectureRoot(t)
	var violations []string
	for _, dir := range []string{"cmd", "internal"} {
		err := filepath.WalkDir(filepath.Join(root, dir), func(path string, d os.DirEntry, walkErr error) error {
			if walkErr != nil || d.IsDir() || !strings.HasSuffix(path, ".go") || strings.HasSuffix(path, "_test.go") {
				return walkErr
			}
			fset := token.NewFileSet()
			file, err := parser.ParseFile(fset, path, nil, 0)
			if err != nil {
				return err
			}
			violations = append(violations, httpServerViolations(fset, file)...)
			return nil
		})
		if err != nil {
			t.Fatalf("walk %s: %v", dir, err)
		}
	}
	for _, v := range violations {
		t.Error(v)
	}
}

// provenance: derived
// verifies: the HTTP-server check is not vacuous (it flags a bare
// ListenAndServe and a server literal without ReadHeaderTimeout)
func TestHTTPServerCheck_FlagsViolations(t *testing.T) {
	t.Parallel()
	const bad = `package x
import "net/http"
func a() { _ = http.ListenAndServe(":1", nil) }
func b() { _ = &http.Server{Handler: nil, IdleTimeout: 1, MaxHeaderBytes: 1} }
`
	const good = `package x
import "net/http"
func a() { _ = &http.Server{ReadHeaderTimeout: 1, IdleTimeout: 1, MaxHeaderBytes: 1} }
`
	count := func(src string) int {
		fset := token.NewFileSet()
		f, err := parser.ParseFile(fset, "x.go", src, 0)
		if err != nil {
			t.Fatal(err)
		}
		return len(httpServerViolations(fset, f))
	}
	if got := count(bad); got != 2 {
		t.Fatalf("bad source violations = %d, want 2", got)
	}
	if got := count(good); got != 0 {
		t.Fatalf("good source violations = %d, want 0", got)
	}
}
