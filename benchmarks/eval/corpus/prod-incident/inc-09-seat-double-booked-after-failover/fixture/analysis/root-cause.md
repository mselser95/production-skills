# Root cause

After a failover the replica rebuilt its availability cache EMPTY instead of from the bookings table. Seat s7 was held by ana; after the failover the replica saw it as free and booked it to bo as well. Fix merged: the cache is rebuilt from the bookings table on failover. Nothing in the logs shows which seats the replica believed free, so the double booking was found by two users arriving at one seat.
