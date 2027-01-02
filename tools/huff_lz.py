"""LZ77 with Huffman codes, for the machine code embedded in the compiler.

emit_lz_code in compiler/common/arena.s decodes it. Bits are read from the top of each byte.

  u32                       size after decoding; bit 31: ARM64 code
  5 code length tables      four for literals and lengths, one for distances (x86-64: one and one)
  symbols until the size is reached

ARM64 code has its own literal table for each byte of an instruction, and distances count
instructions. A symbol below 256 is a byte. The others are a length and are followed by a distance:
numbers from 0 to 3 are their own slot, larger ones have two slots for each power of two and then
the remaining bits. Distance slot REPEAT is the previous distance again.
Code lengths are 4 bits: 0 to 12, 13 + 4 bits: 2 to 17 zeros, 14 + 4 bits: the last one 2 to 17
times more, 15 + 8 bits: 18 to 273 zeros.
"""
import heapq
from collections import Counter

SYMBOLS, SLOTS, REPEAT, LIMIT, LONGEST = 280, 36, 34, 12, 2000


def slot(v):
    """-> slot, number of further bits, their value"""
    if v < 4:
        return v, 0, 0
    k = v.bit_length() - 1
    return 2 * k + (v >> (k - 1) & 1), k - 1, v & ((1 << (k - 1)) - 1)


def code_lengths(freq, size):
    """Best prefix code with at most LIMIT bits (package-merge)"""
    items = sorted((c, s) for s, c in freq.items() if c)
    lengths = [0] * size
    if len(items) == 1:
        lengths[items[0][1]] = 1
        return lengths
    leaves = [(c, (s,)) for c, s in items]
    packages = []
    for _ in range(LIMIT):
        merged = list(heapq.merge(leaves, packages, key=lambda x: x[0]))
        last, packages = merged, [(a[0] + b[0], a[1] + b[1]) for a, b in zip(merged[::2], merged[1::2])]
    for _, symbols in last[:2 * len(items) - 2]:
        for s in symbols:
            lengths[s] += 1
    return lengths


def codes(lengths):
    code, out = 0, {}
    for n in range(1, LIMIT + 1):
        for s, x in enumerate(lengths):
            if x == n:
                out[s] = (code, n)
                code += 1
        code <<= 1
    return out


def length_tokens(lengths):
    """-> [(value, bits), ...]"""
    out, i = [], 0
    while i < len(lengths):
        n = 1
        while i + n < len(lengths) and lengths[i + n] == lengths[i] and n < 273:
            n += 1
        if lengths[i] == 0 and n >= 18:
            out += [(15, 4), (n - 18, 8)]
        elif lengths[i] == 0 and n >= 2:
            n = min(n, 17)
            out += [(13, 4), (n - 2, 4)]
        elif i and lengths[i] == lengths[i - 1] and n >= 3:
            n = min(n, 17)
            out += [(14, 4), (n - 2, 4)]
        else:
            n = 1
            out.append((lengths[i], 4))
        i += n
    return out


def matches(data, shortest, unit):
    """For each position, (length, distance) of earlier copies, longer ones farther away"""
    seen, out = {}, []
    for i in range(len(data)):
        found, best = [], shortest - 1
        key = data[i:i + shortest]
        for j in reversed(seen.get(key, ())):
            if (i - j) % unit:
                continue
            n = 0
            top = min(len(data) - i, LONGEST)
            while n < top and data[j + n] == data[i + n]:
                n += 1
            if n > best:
                best = n
                found.append((n, i - j))
                if n >= 200:
                    break
        seen.setdefault(key, []).append(i)
        out.append(found)
    return out


def parse(data, found, shortest, unit, contexts, lit, dist):
    """Cheapest way to write data with the given code lengths -> [(length or 0, distance), ...]"""
    size = len(data)
    cost, back, last = [1 << 60] * (size + 1), [None] * (size + 1), [0] * (size + 1)
    cost[0] = 0
    length_slot = [slot(n)[:2] for n in range(LONGEST + 1)]
    tries = lambda a, b: [*range(a, min(b, 40) + 1)] + ([b] if b > 40 else [])
    for i in range(size):
        here, table, rep = cost[i], lit[i % contexts], last[i]
        c = here + table[data[i]]
        if c < cost[i + 1]:
            cost[i + 1], back[i + 1], last[i + 1] = c, (0, 0), rep

        def use(a, b, d, price):
            for n in tries(a, b):
                s, bits = length_slot[n - shortest]
                c = here + price + table[256 + s] + bits
                if c < cost[i + n]:
                    cost[i + n], back[i + n], last[i + n] = c, (n, d), d
        if rep:
            n, top = 0, min(size - i, LONGEST)
            while n < top and data[i + n] == data[i + n - rep]:
                n += 1
            if n >= shortest:
                use(shortest, n, rep, dist[REPEAT])
        low = shortest
        for n, d in found[i]:
            s, bits, _ = slot(d // unit - 1)
            use(low, n, d, dist[s] + bits)
            low = min(n, 40) + 1 if n <= 40 else shortest
    out, i = [], size
    while i:
        out.append(back[i])
        i -= back[i][0] or 1
    return out[::-1]


def pack(data, arm64):
    contexts, unit, shortest = (4, 4, 3) if arm64 else (1, 1, 2)
    found, best = matches(data, shortest, unit), None
    lit, dist = [[9] * SYMBOLS for _ in range(contexts)], [6] * SLOTS
    for _ in range(12):
        steps = parse(data, found, shortest, unit, contexts, lit, dist)
        uses, far = [Counter() for _ in range(contexts)], Counter()
        todo, i, rep = [], 0, 0
        for n, d in steps:
            if not n:
                todo.append((i % contexts, data[i], 0, 0))
                uses[i % contexts][data[i]] += 1
            else:
                s, bits, rest = slot(n - shortest)
                todo.append((i % contexts, 256 + s, bits, rest))
                uses[i % contexts][256 + s] += 1
                s, bits, rest = (REPEAT, 0, 0) if d == rep else slot(d // unit - 1)
                todo.append((-1, s, bits, rest))
                far[s] += 1
                rep = d
            i += n or 1
        lit = [code_lengths(u, SYMBOLS) for u in uses]
        dist = code_lengths(far or Counter({0: 1}), SLOTS)
        tables = [*lit, dist]
        out = [t for lengths in tables for t in length_tokens(lengths)]
        book = [codes(t) for t in tables]
        for table, symbol, bits, rest in todo:
            out += [book[table][symbol], (rest, bits)]
        text = "".join(f"{v:0{n}b}" for v, n in out if n)
        text += "0" * (-len(text) % 8)
        packed = (len(data) | arm64 << 31).to_bytes(4, "little") + int(text, 2).to_bytes(len(text) // 8, "big")
        if best is None or len(packed) < len(best):
            best = packed
        # A symbol that did not occur could still be worth using.
        lit = [[x or LIMIT + 1 for x in t] for t in lit]
        dist = [x or LIMIT - 2 for x in dist]
    assert unpack(best) == data
    return best


def unpack(packed):
    head = int.from_bytes(packed[:4], "little")
    size, arm64 = head & 0x7FFFFFFF, head >> 31
    contexts, unit, shortest = (4, 4, 3) if arm64 else (1, 1, 2)
    text, at = "".join(f"{b:08b}" for b in packed[4:]), 0

    def bits(n):
        nonlocal at
        at += n
        return int(text[at - n:at] or "0", 2)
    books = []
    for count in [SYMBOLS] * contexts + [SLOTS]:
        lengths = []
        while len(lengths) < count:
            x = bits(4)
            lengths += [x] if x < 13 else [0] * (bits(4) + 2) if x == 13 else [lengths[-1]] * (bits(4) + 2) if x == 14 else [0] * (bits(8) + 18)
        books.append({f"{c:0{n}b}": s for s, (c, n) in codes(lengths).items()})

    def symbol(book):
        nonlocal at
        n = 1
        while text[at:at + n] not in book:
            n += 1
        at += n
        return book[text[at - n:at]]

    def number(s):
        return s if s < 4 else ((2 | s & 1) << (s // 2 - 1)) + bits(s // 2 - 1)
    out, distance = bytearray(), 0
    while len(out) < size:
        s = symbol(books[len(out) % contexts])
        if s < 256:
            out.append(s)
            continue
        n = number(s - 256) + shortest
        s = symbol(books[-1])
        if s != REPEAT:
            distance = (number(s) + 1) * unit
        for _ in range(n):
            out.append(out[-distance])
    return bytes(out)


def write_inc(path, packed, raw_size, note):
    # Eight more bytes: the decoder reads that far ahead.
    lines = [f"# Packed by tools/huff_lz.py: {raw_size} bytes -> {len(packed)} ({note})"]
    data = packed + bytes(8)
    lines += [".byte " + ",".join(f"0x{b:02x}" for b in data[i:i + 16]) for i in range(0, len(data), 16)]
    path.write_text("\n".join(lines) + "\n")
