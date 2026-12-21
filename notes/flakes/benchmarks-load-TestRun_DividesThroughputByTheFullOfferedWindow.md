# benchmarks/load TestRun_DividesThroughputByTheFullOfferedWindow

- When: 2026-12-05, during `make coverage` on a service generated from prod-new/template (branch b5/fix-pprof-cov).
- Where: golang:1.26.6 image, uid 1000:1000, no --cpus limit on that run, coverage run (`go test -count=1 -coverpkg=./...`).
- Failure: `--- FAIL: TestRun_DividesThroughputByTheFullOfferedWindow (0.20s)` in package benchmarks/load (FAIL benchmarks/load 1.292s); assertion text not captured.
- Passed on re-run; NOT retried as evidence; unreproduced. Not investigated or fixed.
