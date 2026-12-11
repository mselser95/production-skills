# Root cause

The process was killed (power loss) between the data write and the index write of a record. After the restart the record existed without an index entry and reads for it returned nothing. Fix merged: the two writes became one atomic rename. The harness replays events only; it has no way to kill the process between two writes. Restart logs do not say whether the previous shutdown was clean.
