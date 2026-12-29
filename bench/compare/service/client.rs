// Generate nothing during the timed loop. Python supplies independent
// byte-for-byte reference responses for all warmup and timed exchanges.
use std::fs;
use std::io::{Read, Write};
use std::net::{Ipv4Addr, Shutdown, TcpStream};
use std::sync::Barrier;
use std::thread;
use std::time::{Duration, Instant};

fn next<'a>(source: &mut &'a [u8]) -> &'a [u8] {
    let size = u16::from_le_bytes(source[..2].try_into().unwrap()) as usize;
    let frame = &source[2..size + 2];
    *source = &source[size + 2..];
    frame
}

fn main() {
    // An invalid reply must fail the run even if other threads are at a barrier.
    std::panic::set_hook(Box::new(|info| {
        eprintln!("{info}");
        std::process::exit(1);
    }));
    let args: Vec<_> = std::env::args().collect();
    let port: u16 = args[1].parse().unwrap();
    let clients: usize = args[2].parse().unwrap();
    let warmup: usize = args[3].parse().unwrap();
    let data = fs::read(&args[4]).unwrap();
    let mut source = &data[..];
    let mut frames = vec![];
    while !source.is_empty() {
        frames.push((next(&mut source), next(&mut source)));
    }
    assert_eq!(frames.len() % clients, 0);
    let each = frames.len() / clients;
    assert!(each > warmup);
    let ready = Barrier::new(clients + 1);
    let mut latency = vec![0u64; clients * (each - warmup)];
    let elapsed = thread::scope(|scope| {
        for (requests, samples) in frames
            .chunks_exact(each)
            .zip(latency.chunks_exact_mut(each - warmup))
        {
            let barrier = &ready;
            scope.spawn(move || {
                let timeout = Some(Duration::from_secs(5));
                let mut stream = TcpStream::connect((Ipv4Addr::LOCALHOST, port)).unwrap();
                stream.set_nodelay(true).unwrap();
                stream.set_write_timeout(timeout).unwrap();
                stream.set_read_timeout(timeout).unwrap();
                let mut response = [0u8; 512];
                let mut exchange = |(request, expected): &(&[u8], &[u8])| {
                    stream.write_all(request).unwrap();
                    let reply = &mut response[..expected.len()];
                    stream.read_exact(reply).unwrap();
                    assert_eq!(
                        reply,
                        *expected,
                        "response mismatch for {:?}",
                        String::from_utf8_lossy(request)
                    );
                };
                for case in &requests[..warmup] {
                    exchange(case);
                }
                barrier.wait();
                barrier.wait();
                for (case, ns) in requests[warmup..].iter().zip(samples) {
                    let begin = Instant::now();
                    exchange(case);
                    *ns = begin.elapsed().as_nanos() as u64;
                }
                barrier.wait();
                barrier.wait();
                stream.shutdown(Shutdown::Write).unwrap();
                assert_eq!(stream.read(&mut [0]).unwrap(), 0, "extra response bytes");
            });
        }
        ready.wait();
        let begin = Instant::now();
        ready.wait();
        ready.wait();
        let elapsed = begin.elapsed();
        ready.wait();
        elapsed
    });
    latency.sort_unstable();
    let percentile = |p: usize| latency[(p * latency.len() - 1) / 100];
    println!(
        "{} {} {} {} {}",
        latency.len(),
        elapsed.as_nanos(),
        percentile(50),
        percentile(95),
        percentile(99)
    );
}
