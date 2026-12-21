func (s *Store) Lookup(r *http.Request) (*Stored, bool) {
	k := tenantOf(r) + "|" + r.Header.Get("Idempotency-Key")
	v, ok := s.m[k]
	return v, ok
}
