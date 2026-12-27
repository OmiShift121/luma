"""Executable reference for eleven rounds. build.py emits these loops for each toolchain."""

from pathlib import Path


def ints(n):
    return [0] * n


def doubles(n):
    return [0.0] * n


def load(name):
    return Path(name).read_bytes()


def nest(seed):
    s = seed
    for i in range(1024):
        for j in range(1024):
            s = (s * 33 + (i ^ j)) & 16777215
    return s


def fib(n):
    if n < 2:
        return n
    return fib(n - 1) + fib(n - 2)


def recursion(seed):
    return fib(29 + (seed & 1))


def primes(seed):
    s = 0
    for x in range(2, 60000 + seed):
        d = 2
        while d * d <= x:
            if x % d == 0:
                break
            d += 1
        if d * d > x:
            s += x
    return s


def arithmetic(seed):
    s = seed
    for i in range(650000):
        s = (s * 197 + i) % 1000003
        s = s ^ (s >> 6)
    return s


def matrix(seed):
    a = doubles(9216)
    b = doubles(9216)
    for t in range(9216):
        a[t] = float((t * 3 + seed) % 41)
        b[t] = float((t * 7 + seed) % 53)
    total = 0.0
    for i in range(96):
        for j in range(96):
            dot = 0.0
            for k in range(96):
                dot += a[i * 96 + k] * b[k * 96 + j]
            total += dot
    return int(total)


def partition(a, left, right):
    if left < right:
        pivot = a[right]
        p = left
        for i in range(left, right):
            if a[i] < pivot:
                tmp = a[i]
                a[i] = a[p]
                a[p] = tmp
                p += 1
        last = a[p]
        a[p] = pivot
        a[right] = last
        partition(a, left, p - 1)
        partition(a, p + 1, right)


def quick(seed):
    a = ints(32768)
    state = seed
    for i in range(32768):
        state = (state * 25173 + 13849) & 65535
        a[i] = state
    partition(a, 0, 32767)
    checksum = 0
    for j in range(32768):
        checksum = (checksum * 31 + a[j]) & 16777215
    return checksum


def radix(seed):
    a = ints(32768)
    b = ints(32768)
    state = seed
    for r in range(8):
        for i in range(32768):
            state = (state * 25173 + 13849) & 65535
            a[i] = state
        low = ints(256)
        high = ints(256)
        for j in range(32768):
            item = a[j]
            low[item & 255] += 1
            high[item >> 8] += 1
        for k in range(1, 256):
            low[k] += low[k - 1]
            high[k] += high[k - 1]
        for m in range(32768):
            x = a[32767 - m]
            u = x & 255
            low[u] -= 1
            pos = low[u]
            b[pos] = x
        for n in range(32768):
            y = b[32767 - n]
            v = y >> 8
            high[v] -= 1
            idx = high[v]
            a[idx] = y
        for z in range(32768):
            state = (state * 31 + a[z]) & 65535
    return state


def strings(seed):
    text = load("text.dat")
    s = seed
    for r in range(16):
        for i in range(49152):
            c = text[i]
            if c >= 65 and c <= 90:
                c += 32
            s = (s * 31 + c) & 16777215
    return s


def numbers(seed):
    text = load("numbers.json")
    s = seed
    value = 0
    for r in range(16):
        for i in range(1, 48001):
            c = text[i]
            if c == 44 or c == 93:
                s = (s * 31 + value) & 16777215
                value = 0
            else:
                value = value * 10 + c - 48
    return s


def growing(seed):
    data = list()  # noqa: C408 - the emitter recognizes a list constructor call.
    for i in range(262144):
        data.append((i + seed) & 65535)
    s = seed
    for j in range(262144):
        s = (s * 31 + data[j]) & 16777215
    return s


def files(seed):
    s = seed
    for i in range(64):
        text = load("block.dat")
        s += text[(i * 1009 + seed) & 32767]
    return s


TESTS = [nest, recursion, primes, arithmetic, matrix, quick, radix, strings, numbers, growing, files]


def inputs():
    Path("text.dat").write_bytes((b"HTTP GET /Items?Code=ALPHA&tag=Blue status=200\n" * 1100)[:49152])
    Path("block.dat").write_bytes(bytes(range(32, 96)) * 512)
    Path("numbers.json").write_text(
        "[" + ",".join(str(10000 + (i * 97) % 90000) for i in range(8000)) + "]"
    )
