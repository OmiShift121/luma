use std::hint::black_box;
use std::io::{self, Write};

fn numbers(text: &[u8]) -> i64 {
    let mut sum = 0;
    let mut value = 0;
    let mut negative = false;
    for &c in text {
        match c {
            b'0'..=b'9' => value = value * 10 + i64::from(c - b'0'),
            b'-' => negative = true,
            b',' | b']' => {
                if negative {
                    sum -= value;
                } else {
                    sum += value;
                }
                value = 0;
                negative = false;
            }
            _ => {}
        }
    }
    sum
}

fn hash(bytes: impl Iterator<Item = u8>) -> u64 {
    bytes.fold(14695981039346656037, |h, c| {
        (h ^ u64::from(c)).wrapping_mul(1099511628211)
    })
}

fn append(count: i64, seed: i64) -> i64 {
    let mut items = Vec::new();
    for i in 0..count {
        items.push((i ^ seed) + seed);
    }
    black_box(&items).iter().sum()
}

fn append32(count: i64, seed: i64) -> i64 {
    let mut items = Vec::new();
    for i in 0..count {
        items.push(((i ^ seed) + seed) as i32);
    }
    black_box(&items).iter().map(|&v| i64::from(v)).sum()
}

fn main() {
    let mut args = std::env::args().skip(1);
    let op = args.next().unwrap();
    let mut number = || args.next().unwrap().parse::<i64>().unwrap();
    let batches = number();
    let count = number();
    let seed = number();
    let input = std::fs::read("input").unwrap();
    let mut total = 0u64;
    println!("ready");
    io::stdout().flush().unwrap();
    let mut line = String::new();
    io::stdin().read_line(&mut line).unwrap();
    assert_eq!(line.trim_end(), "go");
    match op.as_str() {
        "append" => {
            for i in 0..batches {
                total = total.wrapping_add(append(count, seed + i) as u64);
            }
        }
        "append32" => {
            for i in 0..batches {
                total = total.wrapping_add(append32(count, seed + i) as u64);
            }
        }
        "json" => {
            for _ in 0..batches * 16 {
                total = total.wrapping_add(numbers(black_box(&input)) as u64);
            }
        }
        "fold" => {
            for _ in 0..batches * 16 {
                let lower = black_box(&input).to_ascii_lowercase();
                total = total.wrapping_add(hash(lower.iter().copied()));
            }
        }
        "inline" => {
            for _ in 0..batches * 16 {
                total =
                    total.wrapping_add(hash(black_box(&input).iter().map(u8::to_ascii_lowercase)));
            }
        }
        _ => panic!("unknown workload"),
    }
    println!("{total}");
}
