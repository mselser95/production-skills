# Root cause

The provider delivered webhook event e9 twice, which its contract allows. The handler applied the credit on every delivery. Fix merged: the handler remembers handled event ids and applies the effect once. The handler log line does not carry the event id, so the two deliveries could not be matched to each other.
