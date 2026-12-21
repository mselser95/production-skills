"""A tiny in-process metrics registry (the real exporter scrapes it)."""


class _Counter:
    def __init__(self):
        self.values = {}

    def inc(self, **labels):
        key = tuple(sorted(labels.items()))
        self.values[key] = self.values.get(key, 0) + 1


class _Histogram:
    def __init__(self):
        self.observations = {}

    def observe(self, value, **labels):
        key = tuple(sorted(labels.items()))
        self.observations.setdefault(key, []).append(value)


class Registry:
    def __init__(self):
        self._counters = {}
        self._histograms = {}

    def counter(self, name):
        return self._counters.setdefault(name, _Counter())

    def histogram(self, name):
        return self._histograms.setdefault(name, _Histogram())

    def counter_value(self, name, **labels):
        return self.counter(name).values.get(tuple(sorted(labels.items())), 0)

    def observations(self, name, **labels):
        return list(self.histogram(name).observations.get(tuple(sorted(labels.items())), []))
