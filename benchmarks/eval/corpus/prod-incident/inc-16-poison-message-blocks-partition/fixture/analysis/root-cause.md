# Root cause

A message the consumer could not process stayed at the head of its partition: failure meant redeliver, with no limit. Fix merged: after 3 failures the message is parked in the dead-letter queue and the consumer moves on. Messages that failed once or twice and then succeeded were handled correctly.
