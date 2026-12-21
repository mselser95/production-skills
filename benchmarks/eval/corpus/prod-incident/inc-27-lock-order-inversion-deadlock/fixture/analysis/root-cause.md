# Root cause

Transfer t1 moved funds from account a to b and took the locks in that order, while transfer t2 moved funds from b to a and took them in the opposite order. Each held the lock the other wanted, and neither could ever proceed. The runtime stayed healthy, the health check answered, and CPU was idle, so nothing alarmed; the stuck transfers were found by a customer report. Fix merged: both locks are always taken in account-id order. The service exported no lock wait time and no held-lock count, so a task parked forever looked like a slow request.
