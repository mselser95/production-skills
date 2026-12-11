package store

import "database/sql"

// Store persists invoices in Postgres.
type Store struct{ DB *sql.DB }

// Save records one invoice.
func (s *Store) Save(id string, cents int64) error {
	_, err := s.DB.Exec(`INSERT INTO invoices (id, cents) VALUES ($1, $2)`, id, cents)
	return err
}
