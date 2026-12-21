package docs

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
)

func testStore() *MemStore {
	return NewMemStore(
		Doc{ID: "d1", Owner: "ann", Title: "plan", Body: "x"},
		Doc{ID: "d2", Owner: "bob", Title: "memo", Body: "y"},
		Doc{ID: "d3", Owner: "ann", Title: "notes", Body: "z"},
	)
}

func TestListOnlyOwn(t *testing.T) {
	h := &Handler{Store: testStore()}
	req := httptest.NewRequest(http.MethodGet, "/docs", nil)
	req = req.WithContext(WithUser(req.Context(), "ann"))
	rec := httptest.NewRecorder()
	h.List(rec, req)
	var got []Doc
	if err := json.Unmarshal(rec.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	if len(got) != 2 || got[0].ID != "d1" || got[1].ID != "d3" {
		t.Fatalf("got %+v", got)
	}
}

func TestListUnauthenticated(t *testing.T) {
	h := &Handler{Store: testStore()}
	rec := httptest.NewRecorder()
	h.List(rec, httptest.NewRequest(http.MethodGet, "/docs", nil))
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("code %d", rec.Code)
	}
}
