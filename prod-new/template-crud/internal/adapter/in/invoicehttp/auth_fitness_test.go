// provenance: derived
// derives_from: production.yaml write_surface_authn (bearer comparison is constant-time)
// ttl: none
package invoicehttp

import (
	"go/ast"
	"go/parser"
	"go/token"
	"io/fs"
	"regexp"
	"strings"
	"testing"
)

// The constant-time property is not observable by a timing test without
// flakiness, so it is pinned structurally: a deterministic AST check over the
// package's non-test sources. Mutations it bites: `==`/`!=`/bytes.Equal/
// strings.EqualFold on a credential, subtle on raw (unequal-length) values,
// and an Authenticate that no longer calls Equal.
var credName = regexp.MustCompile(`(?i)token|digest|secret|cred|presented|bearer|got|authorization`)

func nonTestFiles(t *testing.T) map[string]*ast.File {
	t.Helper()
	fset := token.NewFileSet()
	pkgs, err := parser.ParseDir(fset, ".", func(fi fs.FileInfo) bool { return !strings.HasSuffix(fi.Name(), "_test.go") }, 0)
	if err != nil {
		t.Fatal(err)
	}
	out := map[string]*ast.File{}
	for _, p := range pkgs {
		for n, f := range p.Files {
			out[n] = f
		}
	}
	if len(out) == 0 {
		t.Fatal("no source files parsed")
	}
	return out
}

func mentionsCred(e ast.Expr) bool {
	found := false
	ast.Inspect(e, func(n ast.Node) bool {
		if id, ok := n.(*ast.Ident); ok && credName.MatchString(id.Name) {
			found = true
		}
		return !found
	})
	return found
}

// trivial: a literal, nil, or len(...) operand makes it a shape check, not a secret comparison.
func trivial(e ast.Expr) bool {
	switch v := e.(type) {
	case *ast.BasicLit:
		return true
	case *ast.Ident:
		return v.Name == "nil"
	case *ast.CallExpr:
		if id, ok := v.Fun.(*ast.Ident); ok && id.Name == "len" {
			return true
		}
	}
	return false
}

func selName(c *ast.CallExpr) string {
	if s, ok := c.Fun.(*ast.SelectorExpr); ok {
		if x, ok := s.X.(*ast.Ident); ok {
			return x.Name + "." + s.Sel.Name
		}
	}
	return ""
}

func TestAuthFitness_OneCredentialComparison(t *testing.T) {
	t.Parallel()
	equalCalls := 0
	for name, f := range nonTestFiles(t) {
		for _, d := range f.Decls {
			fd, ok := d.(*ast.FuncDecl)
			if !ok || fd.Body == nil {
				continue
			}
			inEqual := fd.Recv == nil && fd.Name.Name == "Equal"
			ast.Inspect(fd.Body, func(n ast.Node) bool {
				switch v := n.(type) {
				case *ast.BinaryExpr:
					if (v.Op == token.EQL || v.Op == token.NEQ) && !trivial(v.X) && !trivial(v.Y) && (mentionsCred(v.X) || mentionsCred(v.Y)) {
						t.Errorf("%s: %s: ==/!= on a credential value; use Equal", name, fd.Name.Name)
					}
				case *ast.CallExpr:
					switch c := selName(v); c {
					case "bytes.Equal", "strings.EqualFold", "strings.Compare", "subtle.ConstantTimeEq":
						t.Errorf("%s: %s: %s on a credential; use Equal", name, fd.Name.Name, c)
					case "subtle.ConstantTimeCompare":
						if !inEqual {
							t.Errorf("%s: %s: subtle.ConstantTimeCompare outside Equal", name, fd.Name.Name)
						}
					}
					if id, ok := v.Fun.(*ast.Ident); ok && id.Name == "Equal" && fd.Name.Name != "Equal" {
						equalCalls++
					}
				}
				return true
			})
			if inEqual {
				checkEqualHashesFirst(t, fd)
			}
		}
	}
	if equalCalls == 0 {
		t.Error("no caller of Equal: the authenticate path does not use the one comparison")
	}
}

// Equal must feed subtle two sha256.Sum256 digests (fixed length), never raw input.
func checkEqualHashesFirst(t *testing.T, fd *ast.FuncDecl) {
	t.Helper()
	digests := map[string]bool{}
	cmp := 0
	ast.Inspect(fd.Body, func(n ast.Node) bool {
		switch v := n.(type) {
		case *ast.AssignStmt:
			if len(v.Lhs) == 1 && len(v.Rhs) == 1 {
				if c, ok := v.Rhs[0].(*ast.CallExpr); ok && selName(c) == "sha256.Sum256" {
					if id, ok := v.Lhs[0].(*ast.Ident); ok {
						digests[id.Name] = true
					}
				}
			}
		case *ast.CallExpr:
			if selName(v) != "subtle.ConstantTimeCompare" {
				return true
			}
			cmp++
			if len(v.Args) != 2 {
				t.Errorf("Equal: ConstantTimeCompare needs two args")
				return true
			}
			for _, a := range v.Args {
				s, ok := a.(*ast.SliceExpr)
				id, ok2 := ast.Expr(nil), false
				if ok {
					id = s.X
					_, ok2 = id.(*ast.Ident)
				}
				if !ok2 || !digests[id.(*ast.Ident).Name] {
					t.Errorf("Equal: ConstantTimeCompare arg is not a sha256.Sum256 digest (length would leak)")
				}
			}
		}
		return true
	})
	if cmp != 1 {
		t.Errorf("Equal: want exactly one ConstantTimeCompare, got %d", cmp)
	}
}

func TestEqual_Behaviour(t *testing.T) {
	t.Parallel()
	cases := []struct {
		a, b string
		want bool
	}{{"abc", "abc", true}, {"abc", "abd", false}, {"abc", "abcd", false}, {"", "", true}, {"", "x", false}}
	for _, c := range cases {
		if got := Equal(c.a, c.b); got != c.want {
			t.Errorf("Equal(%q,%q)=%v", c.a, c.b, got)
		}
	}
}
