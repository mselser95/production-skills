# Root cause

The client timed out on write w42 and retried it. The retried write was applied at 12:00:03; the ORIGINAL request, still in flight in the network, was applied at 12:00:07. The service had no way to tell they were one logical write, so w42 took effect twice. Fix merged: applying a write is deduplicated on its logical id. Other timeouts in the same window were genuinely lost requests and were retried correctly once.
