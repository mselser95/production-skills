# Product catalogue reads

- 50,000 products in PostgreSQL; the catalogue changes about 5 writes per second.
- 6,000 reads per second at peak; 98 percent of them hit the same 2 percent of products (the current promotions).
- Database p99 read latency is 180 ms at peak; the target is 30 ms.
- Product pages may show data up to 60 seconds old. Prices at checkout are re-read from the database.
- Team of 5 with experience of Redis.
