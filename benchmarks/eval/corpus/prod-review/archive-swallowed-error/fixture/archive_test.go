package archive

import (
	"errors"
	"testing"
)

type memSink struct {
	data map[string][]byte
	fail map[string]bool
}

func (m *memSink) Put(key string, body []byte) error {
	if m.fail[key] {
		return errors.New("put failed")
	}
	if m.data == nil {
		m.data = map[string][]byte{}
	}
	m.data[key] = body
	return nil
}

type memMarker struct{ done []string }

func (m *memMarker) MarkDone(day string) error { m.done = append(m.done, day); return nil }

func TestArchiveStores(t *testing.T) {
	s := &memSink{}
	if err := Archive(s, Record{Key: "k", Body: []byte("v")}); err != nil || string(s.data["k"]) != "v" {
		t.Fatalf("err=%v data=%v", err, s.data)
	}
}

func TestArchiveWrapsError(t *testing.T) {
	s := &memSink{fail: map[string]bool{"k": true}}
	if err := Archive(s, Record{Key: "k"}); err == nil {
		t.Fatal("want error")
	}
}
