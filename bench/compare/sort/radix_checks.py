"""Compare every radix implementation with Python's sorted(), one key at a time."""
import random
import subprocess

# These programs run outside the timed section. Give the sorts the input length
# at runtime so bounds checks and sampling cannot depend on a fixed array size.
DRIVER = {
    'lm': '''import * as fs from "fs";
fn main() {
    let xs = Vec<i64>.new();
    let work = Vec<i64>.new();
    while (true) {
        const line = fs.readLine();
        if (line == null) { break; }
        try {
            xs.push(i64.parse(line)?);
            work.push(0);
        } catch (e) { panic("invalid test input"); }
    }
    assert(radixSortI64(xs, work));
    for (const x of xs) { println(x); }
}
''',
    'c': r'''#include <inttypes.h>
#include <stdio.h>
int main(void) {
    int64_t xs[16384], scratch[16384];
    int n = 0;
    while (n < 16384 && scanf("%" SCNd64, &xs[n]) == 1) ++n;
    radix_sort(xs, scratch, n);
    for (int i = 0; i < n; ++i) printf("%" PRId64 "\n", xs[i]);
    return 0;
}
''',
    'rs': '''fn main() {
    let mut xs: Vec<i64> = std::io::stdin().lines()
        .map(|line| line.unwrap().parse().unwrap()).collect();
    let mut scratch = vec![0; xs.len()];
    radix_sort(&mut xs, &mut scratch);
    for x in xs { println!("{}", x); }
}
''',
}


def inputs(seed):
    rng = random.Random(seed)
    low, high = -(1 << 63), (1 << 63) - 1
    for n in (0, 1, 2, 63, 64, 65, 257, 4095, 4096, 4097, 16384):
        yield f"full-width-{n}", [rng.randint(low, high) for _ in range(n)]
    yield "extremes", [high, low, 1, 0, -1] * 1000
    yield "ordered", list(range(4096))
    yield "reversed", list(reversed(range(4096)))
    yield "duplicates", [42] * 4097
    for span in (255, 256, 65535, 65536, 2097151, 2097152):
        yield f"span-{span}", [span, 0] + [rng.randint(0, span) for _ in range(4094)]
    for base in (low, -1000000, high - 2000000):
        xs = [base + 2000000, base] + [base + rng.randint(0, 2000000) for _ in range(9998)]
        yield f"pair-{base}", xs
        # The sample accepts these keys. A late outlier must leave the full
        # input intact for the fallback, including the first 128 items.
        for index, value in ((128, low), (-1, high)):
            if not base <= value <= base + 2000000:
                altered = xs.copy()
                altered[index] = value
                yield f"pair-{base}-outlier-{index}", altered


def verify(programs, seed):
    count = 0
    for name, xs in inputs(seed):
        data = b"".join(b"%d\n" % x for x in xs)
        want = b"".join(b"%d\n" % x for x in sorted(xs))
        for program in programs:
            out = subprocess.check_output([program], input=data, timeout=30)
            if out.replace(b"\r\n", b"\n") != want:
                raise RuntimeError(f"{program.name} disagrees with sorted() for {name}, seed={seed}")
        count += 1
    print(f"Verified {count} arrays against sorted() in {len(programs)} radix builds")
    return count
