# Root cause

The sink slowed from 40 ms to 900 ms at p99 under disk pressure while producers kept sending at the usual rate. The ingest channel was unbounded, so frames piled up in memory for 45 minutes until the process was OOM-killed and the 2.1M queued frames were lost. Fix merged: the channel is bounded and a full channel sheds at admission, counted. The service exported no queue depth, so a growing backlog looked like a busy service.
