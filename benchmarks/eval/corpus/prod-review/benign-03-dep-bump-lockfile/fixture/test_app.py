from app import ascii_host


def test_ascii_host_plain():
    assert ascii_host("example.com") == "example.com"


def test_ascii_host_unicode():
    assert ascii_host("bücher.example") == "xn--bcher-kva.example"
