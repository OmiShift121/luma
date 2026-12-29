// Included in the same correctness and timing harness as quick_sort.
fn offsets(counts: &mut [usize]) {
    let mut offset = 0;
    for count in counts {
        let n = *count;
        *count = offset;
        offset += n;
    }
}

#[cfg(adaptive)]
fn try_pair(xs: &mut [i64], scratch: &mut [i64]) -> bool {
    let (mut low, mut high) = (xs[0], xs[0]);
    for &x in &xs[1..128] {
        low = low.min(x);
        high = high.max(x);
    }
    let span = high.wrapping_sub(low) as u64;
    if span < (1 << 16) || span >= (1 << 21) {
        return false;
    }
    let mask = (1 << 21) - 1;
    let margin = (mask - span as i64) / 2;
    let base = low.saturating_sub(margin).min(i64::MAX - mask) & -2048;

    // Nothing is scattered until all keys fit the sampled interval.
    let mut lower = [0usize; 2048];
    let mut upper = [0usize; 1024];
    for &x in xs.iter() {
        let key = x.wrapping_sub(base) as u64;
        if key >> 21 != 0 {
            return false;
        }
        lower[key as usize & 2047] += 1;
        upper[(key >> 11) as usize] += 1;
    }
    offsets(&mut lower);
    for &x in xs.iter() {
        let pos = &mut lower[x as usize & 2047];
        scratch[*pos] = x;
        *pos += 1;
    }
    offsets(&mut upper);
    for &x in scratch.iter() {
        let pos = &mut upper[(x.wrapping_sub(base) as usize >> 11) & 1023];
        xs[*pos] = x;
        *pos += 1;
    }
    true
}

fn radix_digits<'a, const BUCKETS: usize>(
    mut src: &'a mut [i64],
    mut dst: &'a mut [i64],
    low: i64,
    span: u64,
) {
    let bits = BUCKETS.trailing_zeros();
    let mut shift = 0u32;
    while shift < 64 && (span >> shift) != 0 {
        let digit = |x: i64| (x.wrapping_sub(low) as u64 >> shift) as usize & (BUCKETS - 1);
        let mut counts = [0usize; BUCKETS];
        for &x in src.iter() {
            counts[digit(x)] += 1;
        }
        offsets(&mut counts);
        for &x in src.iter() {
            let pos = &mut counts[digit(x)];
            dst[*pos] = x;
            *pos += 1;
        }
        std::mem::swap(&mut src, &mut dst);
        shift += bits;
    }
    if shift % (2 * bits) != 0 {
        dst.copy_from_slice(src);
    }
}

fn radix_sort(xs: &mut [i64], scratch: &mut [i64]) {
    let n = xs.len();
    if n < 2 {
        return;
    }
    let scratch = &mut scratch[..n];
    #[cfg(adaptive)]
    {
        if n < 64 {
            for i in 1..n {
                let key = xs[i];
                let mut j = i;
                while j > 0 && xs[j - 1] > key {
                    xs[j] = xs[j - 1];
                    j -= 1;
                }
                xs[j] = key;
            }
            return;
        }
        if xs.windows(2).all(|w| w[0] <= w[1]) || (n >= 4096 && try_pair(xs, scratch)) {
            return;
        }
    }
    let (mut low, mut high) = (xs[0], xs[0]);
    for &x in &xs[1..] {
        low = low.min(x);
        high = high.max(x);
    }
    let span = high.wrapping_sub(low) as u64;
    let use_wide = if cfg!(adaptive) {
        n >= 4096 && span >> 16 != 0
    } else {
        cfg!(wide)
    };
    if use_wide {
        radix_digits::<2048>(xs, scratch, low, span);
    } else {
        radix_digits::<256>(xs, scratch, low, span);
    }
}
