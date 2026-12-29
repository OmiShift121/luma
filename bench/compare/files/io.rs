use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};

fn start() {
    println!("ready");
    io::stdout().flush().unwrap();
    let mut line = String::new();
    io::stdin().read_line(&mut line).unwrap();
    assert_eq!(line.trim_end(), "go");
}

fn sample(buf: &[u8], size: usize) -> usize {
    assert_eq!(buf.len(), size);
    buf.len() + buf[0] as usize + buf[size / 2] as usize + buf[size - 1] as usize
}

fn overwrite(buf: &[u8]) -> io::Result<()> {
    let mut file = OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(false)
        .open("out")?;
    if file.metadata()?.len() != buf.len() as u64 {
        file.set_len(0)?;
    }
    file.write_all(buf)
}

fn main() -> io::Result<()> {
    let mut args = std::env::args().skip(1);
    let op = args.next().unwrap();
    let size = args.next().unwrap().parse::<usize>().unwrap();
    let count = args.next().unwrap().parse::<usize>().unwrap();
    let mut total = 0;
    match op.as_str() {
        "read-text" => {
            start();
            for _ in 0..count {
                total += sample(fs::read_to_string("text")?.as_bytes(), size);
            }
        }
        "reuse-text" => {
            let mut text = String::with_capacity(size + 1);
            start();
            for _ in 0..count {
                text.clear();
                File::open("text")?.read_to_string(&mut text)?;
                total += sample(text.as_bytes(), size);
            }
        }
        "read-owned" => {
            start();
            for _ in 0..count {
                total += sample(&fs::read("bytes")?, size);
            }
        }
        "aligned-text" | "aligned-bytes" => {
            // Byte-oriented control with the same alignment and length check as C.
            let text = op == "aligned-text";
            let path = if text { "text" } else { "bytes" };
            let mut storage = vec![0u8; size + 64];
            let offset = storage.as_ptr().align_offset(64);
            let buf = &mut storage[offset..offset + size + usize::from(text)];
            if !text {
                File::open(path)?.read_exact(buf)?;
            }
            start();
            for _ in 0..count {
                let mut file = File::open(path)?;
                if text {
                    let n = file.read(buf)?;
                    assert!(n <= size);
                    file.read_exact(&mut buf[n..size])?;
                } else {
                    file.read_exact(buf)?;
                }
                total += sample(&buf[..size], size);
            }
        }
        "read-bytes" => {
            let mut buf = vec![0; size];
            File::open("bytes")?.read_exact(&mut buf)?;
            start();
            for _ in 0..count {
                File::open("bytes")?.read_exact(&mut buf)?;
                total += sample(&buf, size);
            }
        }
        "write-text" | "overwrite-text" => {
            let data = [fs::read_to_string("text")?, fs::read_to_string("other")?];
            let in_place = op == "overwrite-text";
            start();
            for i in 0..count {
                let text = &data[i & 1];
                if in_place {
                    overwrite(text.as_bytes())?;
                } else {
                    fs::write("out", text)?;
                }
                total += text.len();
            }
        }
        "write-bytes" | "create-bytes" | "overwrite" => {
            let mut buf = fs::read("bytes")?;
            let create = op == "create-bytes";
            let in_place = op == "overwrite";
            let paths: Vec<_> = if create {
                (0..count).map(|i| format!("new-{i}")).collect()
            } else {
                Vec::new()
            };
            start();
            for i in 0..count {
                buf[0] = (i & 1) as u8;
                if in_place {
                    overwrite(&buf)?;
                } else {
                    fs::write(if create { &paths[i] } else { "out" }, &buf)?;
                }
                total += buf.len();
            }
        }
        _ => panic!("unknown operation"),
    }
    println!("{total}");
    Ok(())
}
