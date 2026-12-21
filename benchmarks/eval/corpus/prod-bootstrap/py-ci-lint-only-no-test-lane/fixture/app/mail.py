import requests


def send_receipt(url, account, cents):
    return requests.post(url, json={"account": account, "cents": cents}, timeout=5)
