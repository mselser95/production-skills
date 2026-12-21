# Root cause

Reads were switched to the new column on a timer, not on backfill completion. Rows not yet copied read as empty. Fix merged: the switch is refused until every row is in the new column. Rows copied before the switch read correctly throughout.
