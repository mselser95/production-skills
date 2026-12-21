# Invoicing

- 40 GB today, growing about 30 percent a year.
- 300 write transactions per second at peak. Each one is atomic across an invoice, its lines and its ledger entries (about 12 rows in 4 tables).
- Finance runs ad hoc reports that join 6 tables and change every month.
- Team: 12 engineers who know PostgreSQL. One region.
