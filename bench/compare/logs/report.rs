use std::fs::File;
use std::io::{self, Read};

fn fill(mut file: File, data: &mut [u8]) -> io::Result<usize> {
    let mut size = 0;
    while size < data.len() {
        match file.read(&mut data[size..]) {
            Ok(0) => break,
            Ok(n) => size += n,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(e) => return Err(e),
        }
    }
    Ok(size)
}

fn main() {
    let mut data = [0u8; 65535];
    let (mut requests, mut errors, mut bytes) = (0i64, 0i64, 0i64);
    let (mut slow, mut peak, mut invalid) = (0i64, 0i64, 0i64);
    for path in std::env::args_os().skip(1) {
        let size = match File::open(path).and_then(|file| fill(file, &mut data)) {
            Ok(n) if n < data.len() => n,
            _ => {
                println!("input error");
                std::process::exit(2);
            }
        };
        let mut end = size;
        if end > 0 && data[end - 1] != b'\n' {
            data[end] = b'\n';
            end += 1;
        }

        let (mut field, mut digits, mut number) = (0i64, 0i64, 0i64);
        let (mut status, mut length) = (0i64, 0i64);
        for (i, &c) in data[..end].iter().enumerate() {
            if c.is_ascii_digit() && digits < 9 {
                number = number * 10 + i64::from(c) - 48;
                digits += 1;
                continue;
            }
            if c == b',' && field == 0 && digits == 3 && (100..600).contains(&number) {
                status = number;
                field = 1;
            } else if c == b',' && field == 1 && digits > 0 {
                length = number;
                field = 2;
            } else if c == b'\n' {
                if field == 2 && digits > 0 {
                    requests += 1;
                    if status >= 500 {
                        errors += 1;
                    }
                    bytes += length;
                    if number > 500000 {
                        slow += 1;
                    }
                    peak = peak.max(number);
                } else {
                    invalid += 1;
                }
                field = 0;
            } else if c == b'\r' && i + 1 < size && data[i + 1] == b'\n' {
                continue;
            } else {
                field = 3;
            }
            number = 0;
            digits = 0;
        }
    }
    println!("requests={requests} errors={errors} bytes={bytes} slow={slow} peak_us={peak} invalid={invalid}");
}
