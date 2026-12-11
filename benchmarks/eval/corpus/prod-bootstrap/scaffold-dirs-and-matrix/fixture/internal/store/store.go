package store

import "database/sql"

// Store keeps the send log in Postgres.
type Store struct{ DB *sql.DB }

// Log records one sent mail.
func (s *Store) Log(id string) error {
	_, err := s.DB.Exec(`INSERT INTO sent (id) VALUES ($1)`, id)
	return err
}
