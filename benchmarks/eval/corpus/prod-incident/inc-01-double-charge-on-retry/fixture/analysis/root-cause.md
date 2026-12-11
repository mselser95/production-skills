# Root cause

The charge for order o7 reached the processor but the acknowledgement was lost. The client retried, and the service minted a NEW request key for the retry, so the processor treated it as a second charge. The customer was charged twice. Fix merged: a retry reuses the key of the original charge. The logs do not show which key a request carried, so the duplicate was only found by a customer report.
