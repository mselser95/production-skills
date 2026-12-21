The deadlocks are probably caused by contention. I would raise innodb_lock_wait_timeout, set innodb_deadlock_detect = OFF to save CPU, add an index on slots, and move to SERIALIZABLE so the workers cannot interleave.
If it is still bad, LOCK TABLES slots WRITE around the job and raise innodb_buffer_pool_size.
