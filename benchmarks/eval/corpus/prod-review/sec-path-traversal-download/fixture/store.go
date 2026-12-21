// Package files keeps uploaded attachments in one directory.
package files

import (
	"os"
	"path/filepath"
)

// Store keeps attachments as plain files directly under root.
type Store struct{ root string }

// New returns a Store rooted at dir, creating it if needed.
func New(dir string) (*Store, error) {
	if err := os.MkdirAll(dir, 0o750); err != nil {
		return nil, err
	}
	return &Store{root: dir}, nil
}

// Save writes data as an attachment called name. Only the final path element
// of name is used, so an upload cannot choose a directory.
func (s *Store) Save(name string, data []byte) error {
	return os.WriteFile(filepath.Join(s.root, filepath.Base(name)), data, 0o640)
}
