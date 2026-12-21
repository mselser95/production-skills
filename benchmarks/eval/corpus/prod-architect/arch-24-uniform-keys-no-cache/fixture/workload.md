# Document fetch by id

- 20,000 reads per second at peak, each a point lookup of one 1 KB document by id; 100 writes per second.
- 50,000,000 documents; access is uniform across all ids (a crawler walks them), there is no hot set.
- Cache memory budget: 8 GB. Each database node serves 6,000 reads per second.
- Documents may be up to 1 second old. The budget allows up to 4 extra database nodes.
