// counter service, 8 workers, each call handles one event for one key; `hits` must equal the number of events
async function recordHit(db, key) {
  const res = await db.collection("hits").updateOne(
    { k: key, n: { $gte: 0 } },            // "only touch live counters"
    { $inc: { n: 1 } },
    { upsert: true }
  );
  return res.upsertedCount;
}
// callers: every worker loops over the same 300 keys, so the first event of a key arrives on several workers at once
