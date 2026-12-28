use std::env;
use std::io::{self, Read, Write};
use std::net::{Ipv4Addr, Shutdown, TcpListener, TcpStream};
use std::time::{Duration, Instant};

mod probe;

const GET: &[u8] = b"GET / HTTP/1.1\r\nHost: localhost\r\n\r\n";
const RESPONSE: &[u8] = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: keep-alive\r\n\r\nHello Luma\n";

fn read_frame(stream: &mut TcpStream, mut dst: &mut [u8], probes: usize) -> io::Result<()> {
    if probes == 0 {
        return stream.read_exact(dst);
    }
    while !dst.is_empty() {
        let n = probe::receive(stream, dst, probes)?;
        if n == 0 {
            return Err(io::ErrorKind::UnexpectedEof.into());
        }
        dst = &mut dst[n..];
    }
    Ok(())
}

fn serve(port: u16, count: usize, tcp: bool, probes: usize) -> io::Result<()> {
    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, port))?;
    println!("ready");
    let (mut stream, _) = listener.accept()?;
    drop(listener);
    stream.set_nodelay(true)?;
    if tcp {
        let mut ping = [0; 4];
        for _ in 0..count {
            read_frame(&mut stream, &mut ping, probes)?;
            stream.write_all(&ping)?;
        }
    } else {
        let mut request = [0; GET.len()];
        for _ in 0..count {
            read_frame(&mut stream, &mut request, probes)?;
            stream.write_all(RESPONSE)?;
        }
    }
    // Wait for the client's timer to stop before closing the connection.
    assert_eq!(stream.read(&mut [0])?, 0);
    Ok(())
}

fn exchange(stream: &mut TcpStream, tcp: bool, start: usize, times: &mut [u64], gap: Duration) -> io::Result<()> {
    let mut buf = [0; RESPONSE.len()];
    for (i, elapsed) in (start..).zip(times) {
        // The gap counts toward throughput. Time each reply from its write.
        if !gap.is_zero() {
            let pause = Instant::now();
            while pause.elapsed() < gap {
                std::hint::spin_loop();
            }
        }
        // Four printable bytes, varied by the runtime sequence number.
        let ping = [0, 6, 12, 18].map(|shift| b'!' + ((i >> shift) & 63) as u8);
        let (request, expected) = if tcp {
            (&ping[..], &ping[..])
        } else {
            (GET, RESPONSE)
        };
        let t0 = Instant::now();
        stream.write_all(request)?;
        let reply = &mut buf[..expected.len()];
        stream.read_exact(reply)?;
        assert_eq!(reply, expected, "wrong reply at exchange {i}");
        *elapsed = t0.elapsed().as_nanos() as u64;
    }
    Ok(())
}

fn main() -> io::Result<()> {
    let args: Vec<_> = env::args().collect();
    let port = args[1].parse().unwrap();
    let count: usize = args[2].parse().unwrap();
    let tcp = args[3] == "tcp";
    let value = args[4].parse().unwrap();
    if args.len() == 5 {
        assert!(value <= 128);
        return serve(port, count, tcp, value);
    }
    assert_eq!(args[5], "client");
    let gap = Duration::from_micros(args.get(6).map_or(0, |x| x.parse().unwrap()));
    let warmup = value;
    let timeout = Duration::from_secs(5);
    let mut stream = TcpStream::connect_timeout(&(Ipv4Addr::LOCALHOST, port).into(), timeout)?;
    stream.set_nodelay(true)?;
    stream.set_read_timeout(Some(timeout))?;
    stream.set_write_timeout(Some(timeout))?;
    exchange(&mut stream, tcp, 0, &mut vec![0; warmup], gap)?;
    let mut times = vec![0; count];
    let start = Instant::now();
    exchange(&mut stream, tcp, warmup, &mut times, gap)?;
    let elapsed = start.elapsed();
    stream.shutdown(Shutdown::Write)?;
    assert_eq!(stream.read(&mut [0])?, 0, "extra response bytes");
    times.sort_unstable();
    println!("{} {}", elapsed.as_nanos(), times[(count * 99 - 1) / 100]);
    Ok(())
}
