use std::io::{self, Write};

fn nested(seed: i64) -> i64 {
    let mut total = 0;
    for row in 0..1024 {
        for col in 0..1024 {
            total += ((row ^ col) * (row + seed) + col) & 65535;
        }
    }
    total
}

fn math(seed: i64) -> i64 {
    let mut total = 0;
    for i in 1..=100000 {
        let (mut a, mut b) = (i + seed, i * 3 + 7);
        while b != 0 {
            (a, b) = (b, a % b);
        }
        total += a;
    }
    total
}

fn fold<const REVERSE: bool>(text: &[u8], mut value: i64) -> i64 {
    for _ in 0..32 {
        for &byte in text {
            let mut c = i64::from(byte);
            let upper = if REVERSE {
                c <= 90 && c >= 65
            } else {
                c >= 65 && c <= 90
            };
            if upper {
                c += 32;
            }
            value = (value * 31 + c) & 16777215;
        }
    }
    value
}

fn main() {
    let mut args = std::env::args().skip(1);
    let op = args.next().unwrap();
    let seed = args.next().unwrap().parse::<i64>().unwrap();
    let input = std::fs::read("input").unwrap();
    println!("ready");
    io::stdout().flush().unwrap();
    let mut line = String::new();
    io::stdin().read_line(&mut line).unwrap();
    assert_eq!(line.trim_end(), "go");
    let value = match op.as_str() {
        "nested" => nested(seed),
        "math" => math(seed),
        "forward" => fold::<false>(&input, seed),
        "reverse" => fold::<true>(&input, seed),
        _ => panic!("unknown case"),
    };
    println!("{value}");
}
