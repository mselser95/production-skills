# Flash-sale inventory

- 300 stock decrements per second at peak on a few thousand SKUs; a SKU can have 50 units left and 400 buyers.
- Zero overselling is tolerated: a sold item must exist. Refunds for an oversold unit cost more than the unit.
- Someone suggests two active regions (US, EU) each accepting writes, "for latency".
- The cross-region round trip is 90 ms; the purchase page target is p99 under 800 ms.
- Team of 7; one region holds 95 percent of the customers.
