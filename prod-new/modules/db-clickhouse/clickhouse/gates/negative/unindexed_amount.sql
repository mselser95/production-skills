-- A query the plan gate must flag: amount is in neither ORDER BY, a projection nor a skip index, so every granule is read.
SELECT count() FROM app.events WHERE amount > 99.8
