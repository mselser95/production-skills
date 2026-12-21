"""Small directed-graph helpers."""
from collections import deque


def _nodes(g):
    out = set(g)
    for vs in g.values():
        out.update(vs)
    return out


def shortest_path(g, src, dst):
    nodes = _nodes(g)
    if src not in nodes or dst not in nodes:
        raise KeyError(src if src not in nodes else dst)
    prev = {src: None}
    q = deque([src])
    while q:
        u = q.popleft()
        if u == dst:
            break
        for v in sorted(g.get(u, ())):
            if v not in prev:
                prev[v] = u
                q.append(v)
    if dst not in prev:
        return None
    path = []
    u = dst
    while u is not None:
        path.append(u)
        u = prev[u]
    return path[::-1]


def reachable(g, src):
    if src not in _nodes(g):
        raise KeyError(src)
    seen = {src}
    stack = [src]
    while stack:
        u = stack.pop()
        for v in g.get(u, ()):
            if v not in seen:
                seen.add(v)
                stack.append(v)
    return seen


def has_cycle(g):
    nodes = _nodes(g)
    indeg = {n: 0 for n in nodes}
    for vs in g.values():
        for v in vs:
            indeg[v] += 1
    ready = [n for n in nodes if indeg[n] == 0]
    seen = 0
    while ready:
        u = ready.pop()
        seen += 1
        for v in g.get(u, ()):
            indeg[v] -= 1
            if indeg[v] == 0:
                ready.append(v)
    return seen < len(nodes)
