use std::io::{self, Read};
use std::net::TcpStream;

// Match the Linux x86-64 Luma probe budget without toggling O_NONBLOCK
// on the socket. Both versions resume an ordinary read on exhaustion.
pub fn receive(stream: &mut TcpStream, dst: &mut [u8], probes: usize) -> io::Result<usize> {
    #[cfg(target_os = "linux")]
    {
        use std::os::fd::AsRawFd;
        extern "C" {
            fn recv(fd: i32, buf: *mut u8, len: usize, flags: i32) -> isize;
        }
        const MSG_DONTWAIT: i32 = 0x40;
        for _ in 0..probes {
            // The stream and its exclusive writable slice live through recv.
            let n = unsafe {
                recv(
                    stream.as_raw_fd(),
                    dst.as_mut_ptr(),
                    dst.len(),
                    MSG_DONTWAIT,
                )
            };
            if n >= 0 {
                return Ok(n as usize);
            }
            let err = io::Error::last_os_error();
            if err.kind() != io::ErrorKind::WouldBlock {
                return Err(err);
            }
            std::hint::spin_loop();
        }
    }
    #[cfg(not(target_os = "linux"))]
    assert_eq!(probes, 0);
    stream.read(dst)
}
