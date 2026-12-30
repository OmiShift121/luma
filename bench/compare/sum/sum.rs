#[inline]
fn ordered(start: i64, values: &[i64]) -> i64 {
    values
        .iter()
        .copied()
        .try_fold(start, i64::checked_add)
        .expect("integer overflow")
}

#[cfg(not(guarded))]
#[inline]
fn sum(values: &[i64]) -> i64 {
    ordered(0, values)
}

#[cfg(all(guarded, not(target_feature = "avx2")))]
compile_error!("Guarded Rust benchmark needs AVX2. Use -C target-cpu=native on an AVX2 host.");

#[cfg(guarded)]
#[inline]
fn sum(mut values: &[i64]) -> i64 {
    use std::arch::x86_64::*;
    if !(128..=1 << 30).contains(&values.len()) {
        return ordered(0, values);
    }
    // Commit only blocks whose elements all fit i32. The length limit
    // bounds every prefix of these blocks to [-2^61, 2^61).
    // SAFETY: AVX2 is a build requirement. Each load reads four i64s
    // within a complete 64-value block and permits unaligned addresses.
    unsafe {
        let bias = _mm256_set1_epi64x(1 << 31);
        let high = _mm256_set1_epi64x(!0xffff_ffff);
        let zero = _mm256_setzero_si256();
        let mut committed = zero;
        while let Some((block, rest)) = values.split_first_chunk::<64>() {
            let mut sums = [zero; 4];
            let mut masks = [zero; 4];
            for offset in (0..64).step_by(16) {
                for j in 0..4 {
                    let x = _mm256_loadu_si256(block.as_ptr().add(offset + j * 4).cast());
                    sums[j] = _mm256_add_epi64(sums[j], x);
                    masks[j] = _mm256_or_si256(masks[j], _mm256_add_epi64(x, bias));
                }
            }
            let mask = _mm256_or_si256(
                _mm256_or_si256(masks[0], masks[1]),
                _mm256_or_si256(masks[2], masks[3]),
            );
            if _mm256_testz_si256(mask, high) == 0 {
                break;
            }
            let block_sum = _mm256_add_epi64(
                _mm256_add_epi64(sums[0], sums[1]),
                _mm256_add_epi64(sums[2], sums[3]),
            );
            committed = _mm256_add_epi64(committed, block_sum);
            values = rest;
        }
        let halves = _mm_add_epi64(
            _mm256_castsi256_si128(committed),
            _mm256_extracti128_si256::<1>(committed),
        );
        let prefix = _mm_cvtsi128_si64(_mm_add_epi64(halves, _mm_srli_si128::<8>(halves)));
        ordered(prefix, values)
    }
}

fn main() {
    #[cfg(fixed)]
    let (n, k): (usize, i64) = include!("config.rs");
    #[cfg(not(fixed))]
    let (n, k) = {
        let mut args = std::env::args().skip(1);
        let n = args.next().unwrap().parse::<usize>().unwrap();
        let k = args.next().unwrap().parse::<i64>().unwrap();
        assert!((2..=1 << 24).contains(&n) && (1..=10_000_000_000).contains(&k));
        (n, k)
    };
    let mut values = Vec::new();
    for i in 0..n {
        let value = if cfg!(fixed) { k } else { k ^ (i & 255) as i64 };
        values.push(((i & 1) as i64 * 2 - 1) * value);
    }
    values[n - 1] = 0;
    let mut total = 0_i64;
    for i in 0..(16 * 1024 * 1024 / n) {
        values[0] = (i & 1) as i64;
        total = total.checked_add(sum(&values)).expect("integer overflow");
    }
    println!("{total}");
}

#[test]
fn wide_and_tail() {
    assert_eq!(sum(&[]), 0);
    let mut values = [i32::MIN as i64; 193];
    values[37] = i32::MAX as i64;
    values[97] = 8_888_888_888;
    values[192] = -8_888_888_888;
    assert_eq!(sum(&values), ordered(0, &values));
}

#[test]
#[should_panic(expected = "integer overflow")]
fn overflow_before_cancellation() {
    let mut values = [0; 192];
    values[63] = 1;
    values[64] = i64::MAX;
    values[65] = -1;
    sum(&values);
}

#[test]
#[should_panic(expected = "integer overflow")]
fn underflow_in_tail() {
    let mut values = [0; 129];
    values[127] = -1;
    values[128] = i64::MIN;
    sum(&values);
}
