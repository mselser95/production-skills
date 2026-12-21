# Shared document editor state

- 8,000 reads per second and 1,500 writes per second at peak; one write costs 4 reads' worth of capacity.
- The primary handles 12,000 read-equivalents per second; the next instance class up handles 24,000.
- Every read is of a document its user wrote less than 1 second earlier; a read may be at most 200 ms stale.
- Replica lag p99 is 2.5 s. Team of 4.
