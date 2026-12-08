// "newest held orders of one tenant", called on every dashboard load (~40/s)
db.fx_orders.find({ tenantId: 7, status: "held" }).sort({ createdAt: -1 }).limit(20)
