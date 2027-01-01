use std::{env, hint::black_box, time::Instant};
const N: usize = 1048576;
fn run_loop() -> i64 { let (mut x, mut s) = (42i64, 0i64); for _ in 0..20000000 { x = x * 16807 % 2147483647; if x % 2 == 0 { s += x % 7 } else { s ^= x / 8 } } s }
fn tak(x: i64, y: i64, z: i64) -> i64 { if y < x { tak(tak(x - 1, y, z), tak(y - 1, z, x), tak(z - 1, x, y)) } else { z } }
fn fib(n: i64) -> i64 { if n < 2 { n } else { fib(n - 1) + fib(n - 2) } }
fn mem(src: &[u8], dst: &mut [u8]) -> i64 { let mut t = 0; for i in 0..100 { dst.copy_from_slice(src); dst[N - 1 - i] = 1; t += dst.iter().position(|&b| b == 1).unwrap() as i64; t += (dst == src) as i64; } t }
fn churn() -> i64 { let mut v = vec![String::new(); 1024]; let mut t = 0; for i in 0..1000000usize { let mut s = String::from("key-"); s += &i.to_string(); v[i % 1024] = s; t += v[i * 7 % 1024].len() as i64; } t }
fn b64(s: &[u8]) -> i64 { const A: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"; let mut o = vec![0u8; (s.len() + 2) / 3 * 4];
  for (c, d) in s.chunks(3).zip(o.chunks_exact_mut(4)) { let v = (c[0] as usize) << 16 | (*c.get(1).unwrap_or(&0) as usize) << 8 | *c.get(2).unwrap_or(&0) as usize; d[0] = A[v >> 18 & 63]; d[1] = A[v >> 12 & 63]; d[2] = if c.len() > 1 { A[v >> 6 & 63] } else { b'=' }; d[3] = if c.len() > 2 { A[v & 63] } else { b'=' }; } o.len() as i64 + o[o.len() / 2] as i64 }
// Rust's standard library has no SHA-1, so this is a plain implementation.
fn sha1(data: &[u8]) -> String { let mut h = [0x67452301u32, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0]; let mut m = data.to_vec(); m.push(0x80); while m.len() % 64 != 56 { m.push(0) } m.extend(((data.len() as u64) * 8).to_be_bytes());
  for c in m.chunks_exact(64) { let mut w = [0u32; 80]; for i in 0..16 { w[i] = u32::from_be_bytes(c[i * 4..i * 4 + 4].try_into().unwrap()) } for i in 16..80 { w[i] = (w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16]).rotate_left(1) }
    let [mut a, mut b, mut c2, mut d, mut e] = h; for i in 0..80 { let (f, k) = match i / 20 { 0 => (b & c2 | !b & d, 0x5A827999), 1 => (b ^ c2 ^ d, 0x6ED9EBA1), 2 => (b & c2 | b & d | c2 & d, 0x8F1BBCDC), _ => (b ^ c2 ^ d, 0xCA62C1D6u32) }; let t = a.rotate_left(5).wrapping_add(f).wrapping_add(e).wrapping_add(k).wrapping_add(w[i]); e = d; d = c2; c2 = b.rotate_left(30); b = a; a = t; }
    for (x, y) in h.iter_mut().zip([a, b, c2, d, e]) { *x = x.wrapping_add(y) } } h.iter().map(|x| format!("{x:08x}")).collect() }
fn main() { let a: Vec<String> = env::args().collect(); let src: Vec<u8> = (0..N).map(|i| b"0123456789abcdef"[i % 16]).collect(); let mut dst = vec![0u8; N];
  let mut out = String::new();
  for _ in 0..a[2].parse().unwrap() { let t = Instant::now(); let o = match a[1].as_str() { "loop" => run_loop().to_string(), "tak" => tak(black_box(24), 16, 8).to_string(), "fib" => fib(black_box(32)).to_string(), "mem" => mem(black_box(&src), &mut dst).to_string(), "churn" => churn().to_string(), "sha1" => sha1(&src), _ => b64(&src).to_string() }; out += &format!("{} {}\n", o, t.elapsed().as_nanos()); }
  print!("{}", out); }
