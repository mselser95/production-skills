package archive

import "fmt"

// Record is one item to archive.
type Record struct {
	Key  string
	Body []byte
}

// Sink is the object store the archive writes to.
type Sink interface {
	Put(key string, body []byte) error
}

// Marker records that a day is fully archived.
type Marker interface {
	MarkDone(day string) error
}

// Archive stores one record, wrapping the sink's error with the key.
func Archive(s Sink, r Record) error {
	if err := s.Put(r.Key, r.Body); err != nil {
		return fmt.Errorf("archive %s: %w", r.Key, err)
	}
	return nil
}
