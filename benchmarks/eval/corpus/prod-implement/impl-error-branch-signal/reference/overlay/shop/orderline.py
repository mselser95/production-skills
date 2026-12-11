"""Order-line parsing. Pure: the metrics port is passed in."""


class LineRejected(Exception):
    def __init__(self, reason, line):
        super().__init__("%s: %r" % (reason, line))
        self.reason = reason


def _reject(metrics, reason, line):
    metrics.inc("orderline.rejected", reason=reason)
    raise LineRejected(reason, line)


def parse_order_line(line, metrics):
    parts = line.split(",")
    if len(parts) != 2 or not parts[0] or not parts[1] or not all(c in "0123456789" for c in parts[1]):
        _reject(metrics, "bad_format", line)
    qty = int(parts[1])
    if not 1 <= qty <= 999:
        _reject(metrics, "out_of_range", line)
    return parts[0], qty
