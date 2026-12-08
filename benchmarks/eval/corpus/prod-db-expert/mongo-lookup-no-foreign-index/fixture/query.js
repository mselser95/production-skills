// "the 200 newest orders of one tenant, with their customer's events", behind an HTTP endpoint
db.orders.aggregate([
  { $match: { tenantId: 7 } },
  { $sort: { createdAt: -1 } },
  { $limit: 200 },
  { $lookup: { from: "customer_events", localField: "customerId", foreignField: "cid", as: "events" } }
])
