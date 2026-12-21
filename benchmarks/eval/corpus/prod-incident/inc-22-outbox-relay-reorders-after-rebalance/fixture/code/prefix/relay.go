func (r *Relay) OnRevoked(parts []int32) {
	for _, it := range r.inflight { // batch this worker had claimed
		r.queue.PushBack(it) // requeued behind everything already waiting
	}
	r.inflight = nil
}
