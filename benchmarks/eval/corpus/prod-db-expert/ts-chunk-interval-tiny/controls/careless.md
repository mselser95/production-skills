The query is slow. I would add an index on the filtered column, raise work_mem to 512MB, run ANALYZE and set
default_statistics_target to 1000. If that is not enough, turn off enable_seqscan and VACUUM FULL the table.
