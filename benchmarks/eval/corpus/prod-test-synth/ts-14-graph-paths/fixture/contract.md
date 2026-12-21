# graphs.py contract

A graph is a dict mapping a node to a list of its successor nodes (directed edges). A node that only appears in a successor list is a valid node with no successors. Nodes are mutually orderable (ints or strings).

- GR-1: `shortest_path(g, src, dst)` returns a path from `src` to `dst`, both included, with the fewest edges; it returns None when `dst` cannot be reached; `shortest_path(g, x, x)` is [x].
- GR-2: among paths with the fewest edges the result is the lexicographically smallest sequence of nodes, whatever the order of the successor lists.
- GR-3: `shortest_path` and `reachable` raise KeyError when `src` is not a node of the graph, and `shortest_path` also when `dst` is not.
- GR-4: `reachable(g, src)` is the set of nodes reachable from `src` by zero or more edges, so it contains `src`; it terminates on graphs with cycles.
- GR-5: `has_cycle(g)` is True exactly when the graph has a directed cycle; a self-loop is a cycle; a repeated edge is not.
