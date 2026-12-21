// Package batch runs one function over a list of items.
package batch

import "sync"

// Map runs fn for every item concurrently and returns the results in input order.
// If any call fails it returns the error of the lowest-indexed failing item.
func Map(items []string, fn func(string) (string, error)) ([]string, error) {
	res := make([]string, len(items))
	errs := make([]error, len(items))
	var wg sync.WaitGroup
	for i, it := range items {
		wg.Add(1)
		go func(i int, it string) {
			defer wg.Done()
			res[i], errs[i] = fn(it)
		}(i, it)
	}
	wg.Wait()
	for _, e := range errs {
		if e != nil {
			return nil, e
		}
	}
	return res, nil
}
