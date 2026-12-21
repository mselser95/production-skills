// Package obs is the service's tiny metrics registry and its text exposition.
package obs

import (
	"fmt"
	"io"
	"sort"
	"strconv"
	"strings"
	"sync"
)

type hist struct {
	buckets []float64 // upper bounds, ascending, without +Inf
	counts  []uint64  // cumulative at exposition time; per-bucket here
	sum     float64
	count   uint64
}

// Registry holds counters and histograms keyed by metric name and label set.
type Registry struct {
	mu       sync.Mutex
	counters map[string]map[string]uint64 // name -> rendered labels -> value
	bounds   map[string][]float64         // histogram name -> buckets
	hists    map[string]map[string]*hist
}

// NewRegistry returns an empty registry.
func NewRegistry() *Registry {
	return &Registry{counters: map[string]map[string]uint64{}, bounds: map[string][]float64{}, hists: map[string]map[string]*hist{}}
}

// render sorts the label names and renders `k="v",...`; extra, when non-empty, is appended last (the `le` of a bucket).
func render(labels map[string]string, extra string) string {
	keys := make([]string, 0, len(labels))
	for k := range labels {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	parts := make([]string, 0, len(keys)+1)
	for _, k := range keys {
		parts = append(parts, fmt.Sprintf("%s=%q", k, labels[k]))
	}
	if extra != "" {
		parts = append(parts, extra)
	}
	return strings.Join(parts, ",")
}

// Inc adds one to the counter `name` with these labels.
func (r *Registry) Inc(name string, labels map[string]string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.counters[name] == nil {
		r.counters[name] = map[string]uint64{}
	}
	r.counters[name][render(labels, "")]++
}

// RegisterHistogram declares the buckets (ascending upper bounds) of a histogram. The first registration of a name wins.
func (r *Registry) RegisterHistogram(name string, buckets []float64) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if _, ok := r.bounds[name]; !ok {
		r.bounds[name] = append([]float64(nil), buckets...)
	}
}

// Observe records one value in the histogram `name`; the histogram must have been registered.
func (r *Registry) Observe(name string, labels map[string]string, v float64) {
	r.mu.Lock()
	defer r.mu.Unlock()
	b, ok := r.bounds[name]
	if !ok {
		return
	}
	if r.hists[name] == nil {
		r.hists[name] = map[string]*hist{}
	}
	key := render(labels, "")
	h := r.hists[name][key]
	if h == nil {
		h = &hist{buckets: b, counts: make([]uint64, len(b))}
		r.hists[name][key] = h
	}
	for i, ub := range b {
		if v <= ub {
			h.counts[i]++
			break
		}
	}
	h.sum += v
	h.count++
}

func series(name, labels string) string {
	if labels == "" {
		return name
	}
	return name + "{" + labels + "}"
}

// WriteText writes every series, one `name{labels} value` line each, names and label sets in sorted order.
func (r *Registry) WriteText(w io.Writer) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	names := make([]string, 0)
	for n := range r.counters {
		names = append(names, n)
	}
	sort.Strings(names)
	for _, n := range names {
		keys := make([]string, 0)
		for k := range r.counters[n] {
			keys = append(keys, k)
		}
		sort.Strings(keys)
		for _, k := range keys {
			if _, err := fmt.Fprintf(w, "%s %d\n", series(n, k), r.counters[n][k]); err != nil {
				return err
			}
		}
	}
	hnames := make([]string, 0)
	for n := range r.hists {
		hnames = append(hnames, n)
	}
	sort.Strings(hnames)
	for _, n := range hnames {
		keys := make([]string, 0)
		for k := range r.hists[n] {
			keys = append(keys, k)
		}
		sort.Strings(keys)
		for _, k := range keys {
			h := r.hists[n][k]
			var cum uint64
			lbl := func(le string) string {
				if k == "" {
					return "le=" + strconv.Quote(le)
				}
				return k + ",le=" + strconv.Quote(le)
			}
			for i, ub := range h.buckets {
				cum += h.counts[i]
				fmt.Fprintf(w, "%s %d\n", series(n+"_bucket", lbl(strconv.FormatFloat(ub, 'g', -1, 64))), cum)
			}
			fmt.Fprintf(w, "%s %d\n", series(n+"_bucket", lbl("+Inf")), h.count)
			fmt.Fprintf(w, "%s %s\n", series(n+"_sum", k), strconv.FormatFloat(h.sum, 'g', -1, 64))
			if _, err := fmt.Fprintf(w, "%s %d\n", series(n+"_count", k), h.count); err != nil {
				return err
			}
		}
	}
	return nil
}
