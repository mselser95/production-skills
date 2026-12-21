FINAL is slow, so I would run OPTIMIZE TABLE shop.orders FINAL every few minutes, raise max_threads and max_final_threads, and if that is not enough, just remove FINAL from the query.
