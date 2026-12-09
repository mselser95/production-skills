const f = { a: 1 };
// ddl-lint: allow FILTER-UNRESOLVED the filter is a constant here
db.items.deleteMany(f, {writeConcern: {w: "majority", wtimeout: 5000}});
