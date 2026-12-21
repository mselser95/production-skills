from app.quote import top_up_cents


def test_top_up():
    assert top_up_cents(1000, 0) is not None
