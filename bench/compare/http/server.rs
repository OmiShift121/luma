use std::env;
#[cfg(not(coalesce))]
use std::io::Write;
use std::net::TcpListener;

mod probe;

const RESP: &[u8] =
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 11\r\nConnection: close\r\n\r\nHello Luma\n";

fn main() {
    let mut args = env::args().skip(1);
    let port = args.next().unwrap_or_else(|| "18953".to_string());
    let listener = TcpListener::bind(format!("127.0.0.1:{}", port)).expect("bind failed");
    let workers = args.next().map_or(1, |s| s.parse::<usize>().unwrap());
    let probes = args.next().map_or(0, |s| s.parse::<usize>().unwrap());
    assert!((1..=128).contains(&workers));
    assert!(probes <= 128);
    for _ in 1..workers {
        let shared = listener.try_clone().unwrap();
        std::thread::spawn(move || serve(shared, probes));
    }
    serve(listener, probes);
}

fn serve(listener: TcpListener, probes: usize) {
    let mut buf = [0u8; 1024];
    for stream in listener.incoming() {
        if let Ok(mut s) = stream {
            let _ = s.set_nodelay(true);
            let _ = probe::receive(&mut s, &mut buf, probes);
            #[cfg(not(coalesce))]
            let _ = s.write_all(RESP);
            #[cfg(coalesce)]
            send_final(&s);
        }
    }
}

// Linux only. Closing the socket flushes the final payload with FIN.
#[cfg(coalesce)]
fn send_final(stream: &std::net::TcpStream) {
    use std::os::fd::AsRawFd;
    extern "C" {
        fn send(fd: i32, data: *const u8, len: usize, flags: i32) -> isize;
    }
    const MSG_MORE: i32 = 0x8000;
    const MSG_NOSIGNAL: i32 = 0x4000;
    let mut data = RESP;
    while !data.is_empty() {
        // Both the socket and the immutable response outlive this call.
        let written = unsafe {
            send(
                stream.as_raw_fd(),
                data.as_ptr(),
                data.len(),
                MSG_MORE | MSG_NOSIGNAL,
            )
        };
        if written <= 0 {
            break;
        }
        data = &data[written as usize..];
    }
}
