/* eslint-env mongo */
// Explain gate. Input: env QUERIES_JSON (the content of queries/*.json). For each query run
// explain("executionStats") and FAIL on a COLLSCAN or an in-memory SORT anywhere in the plan tree,
// or on totalDocsExamined / max(nReturned, 1) above the limit. Time is never gated (noisy).
const spec = JSON.parse(process.env.QUERIES_JSON);
const declared = process.env.INDEXES_JSON ? JSON.parse(process.env.INDEXES_JSON).map((i) => i.name) : [];
const used = new Set();
function stages(n, out) {
  if (!n || typeof n !== "object") return out;
  if (n.stage) out.push(n.stage);
  if (n.indexName) used.add(n.indexName);
  for (const k of ["inputStage", "thenStage", "elseStage", "queryPlan"]) if (n[k]) stages(n[k], out);
  for (const k of ["inputStages", "shards"]) if (Array.isArray(n[k])) n[k].forEach((c) => stages(c, out));
  return out;
}
let bad = 0;
for (const q of spec.queries) {
  let cur = db.getSiblingDB("app").getCollection(q.collection).find(q.filter || {});
  if (q.sort) cur = cur.sort(q.sort);
  if (q.limit) cur = cur.limit(q.limit);
  const ex = cur.explain("executionStats");
  const st = stages(ex.queryPlanner.winningPlan, []);
  const why = [];
  if (st.includes("COLLSCAN")) why.push("COLLSCAN");
  if (st.includes("SORT")) why.push("in-memory SORT");
  const es = ex.executionStats;
  const ratio = es.totalDocsExamined / Math.max(es.nReturned, 1);
  if (ratio > spec.maxExaminedPerReturned) why.push(`examined/returned ${ratio.toFixed(1)} > ${spec.maxExaminedPerReturned}`);
  if (why.length) { bad++; print(`FAIL ${q.name}: ${why.join(", ")} [${st.join(">")}]`); }
  else print(`PASS ${q.name} [${st.join(">")}] examined=${es.totalDocsExamined} returned=${es.nReturned}`);
}
for (const n of declared) if (!used.has(n)) { bad++; print(`FAIL unused index ${n}: no query's winning plan uses it`); }
quit(bad ? 1 : 0);
