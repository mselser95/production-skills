# Root cause

Key k9 sent about 4.29 GB in one window. The per-key byte counter was a u32 and the release build wraps on overflow, so the next add of 1000 bytes left the counter at 704 and the limiter read it as an idle key. The tenant was never throttled and ran up egress cost until a cost alarm fired. Fix merged: the counter is a u64 and saturates. The service logged no wrap and no counter-width signal, so a wrapped counter looked like a quiet key.
