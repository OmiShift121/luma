#!/usr/bin/env python3
"""Scripted DNS server for resolver tests. Usage: dns_server.py ADDRESS
Names choose the behavior: see answer()."""
import random, socket, struct, sys, threading

def name(n): return b"".join(bytes([len(p)]) + p.encode() for p in n.split(".") if p) + b"\0"
def rr(owner, t, data): return owner + struct.pack(">HHIH", t, 1, 60, len(data)) + data
A = lambda s: socket.inet_aton(s)
Q = b"\xc0\x0c"

def answer(q, tcp):
    i, labels = 12, []
    while q[i]: labels.append(q[i + 1:i + 1 + q[i]].decode()); i += q[i] + 1
    host = ".".join(labels).lower(); t = struct.unpack(">H", q[i + 1:i + 3])[0]; question = q[12:i + 5]
    def msg(rrs, rcode=0, tc=0, ident=q[:2], qq=question): return ident + struct.pack(">HHHHH", 0x8180 | rcode | tc << 9, 1, len(rrs), 0, 0) + qq + b"".join(rrs)
    addr = lambda n=1: [rr(Q, 1, A("192.0.2.%d" % k)) for k in range(1, n + 1)] if t == 1 else [rr(Q, 28, socket.inet_pton(10, "2001:db8::%x" % k)) for k in range(1, n + 1)]
    h = host.split(".")[0]
    if h == "both": return msg(addr())
    if h.startswith("fuzz"):            # valid header and question, damaged records
        m = msg([rr(Q, 5, name("mid.test")), rr(name("mid.test"), 1, A("192.0.2.9"))] + addr(3)); k = len(msg([]))
        b = bytearray(m[k:])
        for _ in range(random.randrange(1, 6)):
            b[random.randrange(len(b))] = random.choice((0, 1, 5, 12, 28, 63, 64, 191, 192, 255, random.randrange(256)))
        return m[:k] + bytes(b[:random.randrange(len(b) + 1)] if random.random() < .3 else b)
    if h == "v4only": return msg(addr() if t == 1 else [])
    if h == "nodata": return msg([])
    if h == "nx" or host == "short": return msg([], 3)
    if host == "short.corp.test" : return msg(addr())
    if h == "servfail": return msg([], 2)
    if h == "silent": return None
    if h == "big": return msg(addr(40)) if tcp else msg([], tc=1)
    if h == "alias": return msg([rr(Q, 5, name("mid.test")), rr(name("mid.test"), 5, name("End.test"))] + ([rr(name("end.test"), 1, A("192.0.2.9"))] if t == 1 else []))
    if h == "reorder": return msg([rr(name("end.test"), 1, A("192.0.2.9"))] * (t == 1) + [rr(name("mid.test"), 5, name("end.test")), rr(Q, 5, name("mid.test"))])
    if h == "loop": return msg([rr(Q, 5, name("loop2.test")), rr(name("loop2.test"), 5, name("loop.test"))])
    if h == "ptrloop": return msg([rr(b"\xc0" + bytes([12 + len(question)]), 1, A("6.6.6.6"))])
    if h == "trunc": return msg(addr(3))[:-7]
    if h == "spoof": return [msg([rr(Q, 1, A("6.6.6.6"))], ident=b"\0\0"), msg([rr(Q, 1, A("6.6.6.6"))], qq=name("evil.test") + question[-4:]), msg(addr())]
    if h == "stray": return msg([rr(name("other.test"), 1, A("6.6.6.6"))] + addr())
    if h == "badlen": return msg([rr(Q, 1, b"\1\2\3")] + addr())
    return msg([], 3)

def udp(a):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.bind((a, 53))
    while True:
        q, c = s.recvfrom(4096); r = answer(q, False)
        for m in r if isinstance(r, list) else [r] if r else []: s.sendto(m, c)
def tcp(a):
    s = socket.socket(); s.setsockopt(1, 2, 1); s.bind((a, 53)); s.listen(8)
    while True:
        c, _ = s.accept(); q = c.recv(4096)[2:]; r = answer(q, True); m = struct.pack(">H", len(r)) + r
        for k in range(0, len(m), 100): c.sendall(m[k:k + 100])  # several segments
        c.close()
threading.Thread(target=tcp, args=(sys.argv[1],), daemon=True).start(); print("ready", flush=True); udp(sys.argv[1])
