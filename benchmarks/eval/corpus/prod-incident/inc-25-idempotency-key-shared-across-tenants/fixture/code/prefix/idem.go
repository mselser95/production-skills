func (s *Store) Lookup(r *http.Request) (*Stored, bool) {
	k := r.Header.Get("Idempotency-Key") // clients choose short keys like "order-7"
	v, ok := s.m[k]
	return v, ok
}
