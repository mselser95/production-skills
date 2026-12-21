import requests


def run_batch(lines, url):
    sent = []
    for line in lines:
        r = requests.post(url, json=line, timeout=10)
        r.raise_for_status()
        sent.append(line["id"])
    return sent
