import random

from settle.payout import run_batch


class Resp:
    def raise_for_status(self):
        pass


def test_order(monkeypatch):
    monkeypatch.setattr("settle.payout.requests.post", lambda *a, **k: Resp())
    lines = [{"id": i} for i in range(5)]
    random.shuffle(lines)
    assert run_batch(lines, "http://x")[0] == lines[0]["id"]
