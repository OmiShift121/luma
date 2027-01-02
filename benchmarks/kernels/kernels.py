import base64, hashlib, sys, time
N = 1048576
src = b"0123456789abcdef" * (N // 16)
def loop():
    x = 42; s = 0
    for _ in range(20000000):
        x = x * 16807 % 2147483647
        if x % 2 == 0: s += x % 7
        else: s ^= x // 8
    return s
def tak(x, y, z): return tak(tak(x - 1, y, z), tak(y - 1, z, x), tak(z - 1, x, y)) if y < x else z
def fib(n): return n if n < 2 else fib(n - 1) + fib(n - 2)
def mem():
    t = 0; dst = bytearray(N)
    for i in range(100):
        dst[:] = src; dst[N - 1 - i] = 1; t += dst.index(1); t += dst == src
    return t
def churn():
    v = [""] * 1024; t = 0
    for i in range(1000000):
        v[i % 1024] = "key-" + str(i); t += len(v[i * 7 % 1024])
    return t
def b64(): s = base64.b64encode(src); return len(s) + s[len(s) // 2]
f = {"loop": loop, "tak": lambda: tak(24, 16, 8), "fib": lambda: fib(32), "mem": mem, "churn": churn, "sha1": lambda: hashlib.sha1(src).hexdigest(), "b64": b64}[sys.argv[1]]
for _ in range(int(sys.argv[2])):
    t = time.perf_counter_ns(); x = f(); print(x, time.perf_counter_ns() - t)
