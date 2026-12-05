#!/usr/bin/env python3
"""cache-memcached-probe.py - protocol probes run INSIDE a container on the compose network (stdlib only).

  cache-memcached-probe.py plain   HOST CONFIG_JSON            dev profile
  cache-memcached-probe.py tls     HOST CONFIG_JSON CERT_DIR   prod overlay
  cache-memcached-probe.py control HOST                        a server with UDP + binary ON: the probes must SEE it

CONFIG_JSON is `docker compose config --format json`; the `command` of service memcached is the DECLARED flag
list, and `stats settings` of the running server is compared with it. Prints `PASS <what>` / `FAIL <what>`.
"""
import json
import socket
import ssl
import struct
import sys

fails = 0


def check(ok, what):
    global fails
    print(("PASS " if ok else "FAIL ") + what, flush=True)
    if not ok:
        fails += 1


def recv_all(s, stop=b"END\r\n"):
    data = b""
    while not data.endswith(stop):
        chunk = s.recv(65536)
        if not chunk:
            break
        data += chunk
    return data


def connect(host, ctx=None):
    s = socket.create_connection((host, 11211), 3)
    s.settimeout(3)
    if ctx is not None:
        s = ctx.wrap_socket(s, server_hostname="memcached")
    return s


def settings(s):
    s.sendall(b"stats settings\r\n")
    out = {}
    for line in recv_all(s).decode().split("\r\n"):
        p = line.split(" ", 2)
        if len(p) == 3 and p[0] == "STAT":
            out[p[1]] = p[2]
    return out


def size(v):
    v = v.lower()
    mult = {"k": 1024, "m": 1024 * 1024}.get(v[-1], 1)
    return int(v.rstrip("km")) * mult


def declared(cfg):
    cmd = cfg["services"]["memcached"]["command"]
    d = {"-Z": False, "o": {}}
    i = 0
    while i < len(cmd):
        a = cmd[i]
        if a == "-Z":
            d["-Z"] = True
        elif a == "-o":
            i += 1
            for kv in cmd[i].split(","):
                k, _, v = kv.partition("=")
                d["o"][k] = v
        else:
            i += 1
            d[a] = cmd[i]
        i += 1
    return d


def udp_answers(host):
    u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    u.settimeout(1.5)
    try:
        u.sendto(struct.pack(">HHHH", 1, 0, 1, 0) + b"version\r\n", (socket.gethostbyname(host), 11211))
        return b"VERSION" in u.recvfrom(2048)[0]
    except (socket.timeout, ConnectionRefusedError, OSError):
        return False
    finally:
        u.close()


def binary_answers(host, ctx=None):
    """True when the server answers a binary-protocol `version` request with a binary response (magic 0x81)."""
    try:
        s = connect(host, ctx)
        s.sendall(struct.pack(">BBHBBHIIQ", 0x80, 0x0B, 0, 0, 0, 0, 0, 0, 0))
        return s.recv(24)[:1] == b"\x81"
    except (socket.timeout, ConnectionError, ssl.SSLError, OSError):
        return False


def meta_flow(s, key):
    """Stampede protection and stale-while-revalidate on the meta protocol (Scaling Memcache: leases)."""
    def rt(req, n=1):
        s.sendall(req)
        buf = b""
        while buf.count(b"\r\n") < n:
            buf += s.recv(4096)
        return buf.decode()
    first = rt(f"mg {key} N30 v c t\r\n".encode(), 2)
    second = rt(f"mg {key} N30 v c t\r\n".encode(), 2)
    check(" W" in first.split("\r\n")[0] + " " and first.startswith("VA"), "mg N30 on a miss vivifies and hands out the win token (W)")
    check(" Z" in second.split("\r\n")[0] + " " and second.startswith("VA"), "a second mg on the same key is told to wait (Z)")
    check(rt(f"ms {key} 2 T30\r\nhi\r\n".encode()).startswith("HD"), "ms stores (HD)")
    check(rt(f"md {key} I T30\r\n".encode()).startswith("HD"), "md I marks the item stale (HD)")
    st = rt(f"mg {key} v c\r\n".encode(), 2).split("\r\n")[0]
    check(" X" in st + " " and " W" in st + " ", "mg on a stale item returns it with X (stale) and W (you refill)")
    check(rt(b"mn\r\n").startswith("MN"), "mn (meta no-op) answers MN")


def main():
    mode, host = sys.argv[1], sys.argv[2]
    if mode == "control":
        check(udp_answers(host), "control server (-U 11211): the UDP probe gets an answer")
        check(binary_answers(host), "control server (-B auto): the binary probe gets a binary response")
        return
    cfg = json.load(open(sys.argv[3]))
    d = declared(cfg)
    ctx = None
    if mode == "tls":
        cd = sys.argv[4]
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        ctx.minimum_version = ssl.TLSVersion.TLSv1_2
        ctx.load_verify_locations(cd + "/ca.crt")
        ctx.load_cert_chain(cd + "/client.crt", cd + "/client.key")
        # 1. plaintext must NOT work against the TLS server
        try:
            p = connect(host)
            p.sendall(b"version\r\n")
            plain_ok = b"VERSION" in p.recv(100)
        except (socket.timeout, ConnectionError, OSError):
            plain_ok = False
        check(not plain_ok, "TLS is required: a plaintext `version` gets no VERSION answer")
        # 2. a client WITHOUT a certificate must be refused (ssl_verify_mode=2)
        nocert = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        nocert.minimum_version = ssl.TLSVersion.TLSv1_2
        nocert.load_verify_locations(cd + "/ca.crt")
        try:
            c = connect(host, nocert)
            c.sendall(b"version\r\n")
            got = b"VERSION" in c.recv(100)
        except (socket.timeout, ConnectionError, ssl.SSLError, OSError):
            got = False
        check(not got, "mutual TLS: a client without a certificate gets no answer")
    s = connect(host, ctx)
    if mode == "tls":
        print("INFO negotiated", s.version(), s.cipher()[0])
        check(s.version() in ("TLSv1.2", "TLSv1.3"), "real TLS handshake with the client certificate: " + s.version())
    st = settings(s)
    want = {
        "maxbytes": str(int(d["-m"]) * 1024 * 1024),
        "maxconns": d["-c"],
        "num_threads": d["-t"],
        "tcpport": d["-p"],
        "udpport": d["-U"],
        "item_size_max": str(size(d["-I"])),
        "binding_protocol": d["-B"],
        "ssl_enabled": "yes" if d["-Z"] else "no",
        "shutdown_command": "no",
        "auth_enabled_sasl": "no",
        "auth_enabled_ascii": "no",
    }
    if d["-Z"]:
        # observed on 1.6.45: the setting reports OpenSSL's bit mask, so declared 2 ("require") shows as 3
        # (SSL_VERIFY_PEER | SSL_VERIFY_FAIL_IF_NO_PEER_CERT); the refusal itself is probed above.
        want["ssl_verify_mode"] = {"0": "0", "1": "1", "2": "3"}.get(d["o"]["ssl_verify_mode"], d["o"]["ssl_verify_mode"])
        want["ssl_min_version"] = {"0": "tlsv1.0", "1": "tlsv1.1", "2": "tlsv1.2", "3": "tlsv1.3"}[d["o"]["ssl_min_version"]]
        want["ssl_ca_cert"] = d["o"]["ssl_ca_cert"]
    for k, v in want.items():
        check(st.get(k) == v, f"stats settings {k} = {st.get(k)!r} equals the declared {v!r}")
    if not d["-Z"]:
        check(not udp_answers(host), "UDP is off: a UDP `version` gets no answer")
        check(not binary_answers(host), "-B ascii: a binary-protocol request gets no binary response")
    else:
        check(not binary_answers(host, ctx), "-B ascii: a binary-protocol request over TLS gets no binary response")
    meta_flow(s, "mc-live-" + mode)


main()
sys.exit(1 if fails else 0)
