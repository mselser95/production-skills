package docs

import "sort"

// Doc is one stored document. Owner is the user id that created it.
type Doc struct {
	ID    string `json:"id"`
	Owner string `json:"owner"`
	Title string `json:"title"`
	Body  string `json:"body"`
}

// Store is the document storage the handlers read.
type Store interface {
	Get(id string) (Doc, bool)
	ListByOwner(owner string) []Doc
}

// MemStore is an in-memory Store.
type MemStore struct{ docs map[string]Doc }

func NewMemStore(docs ...Doc) *MemStore {
	m := &MemStore{docs: map[string]Doc{}}
	for _, d := range docs {
		m.docs[d.ID] = d
	}
	return m
}

func (m *MemStore) Get(id string) (Doc, bool) {
	d, ok := m.docs[id]
	return d, ok
}

func (m *MemStore) ListByOwner(owner string) []Doc {
	var out []Doc
	for _, d := range m.docs {
		if d.Owner == owner {
			out = append(out, d)
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].ID < out[j].ID })
	return out
}
