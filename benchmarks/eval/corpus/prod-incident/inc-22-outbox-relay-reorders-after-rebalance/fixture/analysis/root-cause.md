# Root cause

Events 1 and 2 of aggregate a1 were queued in order. Worker w1 had claimed event 1 when a rebalance revoked its partition, and the revocation handler pushed the in-flight event to the back of the queue, behind event 2. The new owner delivered 2 then 1, and the billing consumer applied a debit before the credit that funds it. Fix merged: a revoked batch goes back to the head of the queue in its original order. The relay logged each delivery but not the sequence it delivered per aggregate, so a regression was invisible.
