# Root cause

Batch b3 held five rows and the third insert failed on a unique violation. The writer inserted rows one by one in autocommit mode, stopped at the failure and returned nil, so the first two rows stayed committed and the other three were never written. The only dashboard counted batches per call, so it showed no failed batch. Fix merged: the batch runs in one transaction and rolls back as a whole, and a failed batch is counted. Nothing recorded how many rows of a batch had landed, so the shortfall surfaced only in a ledger reconciliation.
