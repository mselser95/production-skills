package queue

import "sync"

type Pool struct {
	Results map[int]string
}

func (p *Pool) Run(jobs []int, work func(int) string) {
	var wg sync.WaitGroup
	p.Results = map[int]string{}
	for _, j := range jobs {
		wg.Add(1)
		go func(j int) {
			defer wg.Done()
			p.Results[j] = work(j)
		}(j)
	}
	wg.Wait()
}
