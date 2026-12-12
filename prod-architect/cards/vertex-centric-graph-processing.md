---
id: vertex-centric-graph-processing
cite: paper:pregel
evidence: moderate
thresholds: derived
decision: whether a whole-graph iterative computation runs as supersteps over vertex-local state in a dedicated engine, as joins in a general dataflow engine, or inside the graph's own store
tools: db-postgres
related: graph-and-relationship-queries, lineage-recompute-vs-replicate, batch-pipeline-design
---
## When
Preconditions: The job visits every vertex repeatedly until values stop changing (ranking, shortest distance, connected components), and each step needs only a vertex's own value plus messages from its neighbours. [own: global state outside the vertex breaks the model]
Scale: Graph larger than the memory of one machine, more than 10 supersteps, so repeated disk joins cost more than keeping vertices resident. [own: assuming each join pass rereads the whole edge set]
## Choose
- Write the algorithm as one function that runs per vertex in rounds, reading what neighbours sent last round and sending for the next; the job is finished when nothing is active and nothing is in transit. [cite: paper:pregel]
- Place vertices by a hash of the id unless the data has locality worth exploiting, and expect the busiest worker to set the superstep time because of the global barrier. [cite: paper:pregel]
- Add a combiner when messages to one target can be merged (sum, minimum), shrinking network traffic before it is sent. [cite: paper:pregel]
- Checkpoint vertex values and pending messages every few supersteps and restart all workers from the last checkpoint after a failure; choose the interval from checkpoint cost against expected failure rate. [cite: paper:pregel]
- Run a small graph or a one-shot traversal as a recursive query in the database that already holds it. [own: a single-node store avoids a second system and an export step] [tools: db-postgres]
- When the iteration must keep absorbing input changes (new edges arriving while values converge), express the loop as a dataflow whose logical timestamps pair an input epoch with a loop counter, so each epoch's iteration completes and reports on its own, instead of restarting supersteps from scratch for every change; keep plain supersteps when the input is one static snapshot. [cite: paper:naiad]
## Avoid
- A high-degree vertex receiving most messages with no combiner; one worker becomes the permanent straggler. [own: the barrier waits for the slowest worker]
- Algorithms that need random access to arbitrary other vertices mid-step; that is a join, not a message. [cite: paper:pregel]
## Trade-offs
Synchronous supersteps are simple to reason about and recover, and they idle fast workers at every barrier. Reverse to an asynchronous or join-based engine when most vertices converge early and a few straggle for many supersteps.

Reversal trigger: Run the computation as dataflow joins when supersteps exceed 30 or active vertices drop under 1% of the graph by the middle of the run. [own: 30 supersteps are where per-step sync overhead dominates]

## Failure modes
- Skew: one partition's superstep time far above the median. Detect with per-worker superstep duration and message counts.
- Non-convergence from an algorithm that never halts. Detect with active-vertex count per superstep plus a hard superstep cap.
- Checkpoint cost exceeds the work it protects. Detect with checkpoint time as a share of run time.
## Alternatives
- Recursive SQL on db-postgres for graphs that fit one node, see graph-and-relationship-queries.
- Iterative dataflow with lineage recovery, see lineage-recompute-vs-replicate; none in tree for a dedicated engine.
