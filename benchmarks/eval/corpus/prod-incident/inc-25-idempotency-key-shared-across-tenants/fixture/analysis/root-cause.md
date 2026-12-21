# Root cause

Two tenants each chose the key order-7. The idempotency store was keyed by the Idempotency-Key header alone, so tenant tb's request found tenant ta's stored response and got it back as if it were their own: another tenant's transfer, with its account details, and no transfer was made for tb. Fix merged: the key is scoped by tenant. A hit logged the key but never whose it was, so a cross-tenant hit looked like any replay.
