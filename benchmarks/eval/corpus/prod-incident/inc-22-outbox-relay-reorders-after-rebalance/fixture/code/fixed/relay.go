func (r *Relay) OnRevoked(parts []int32) {
	sort.Slice(r.inflight, func(i, j int) bool { return r.inflight[i].Seq < r.inflight[j].Seq })
	r.queue.PushFrontAll(r.inflight) // back at the head, original order
	r.inflight = nil
}
