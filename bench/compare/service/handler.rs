fn decimal(out: &mut [u8], at: usize, mut n: i64) -> usize {
    let mut end = at;
    loop {
        out[end] = b'0' + (n % 10) as u8;
        end += 1;
        n /= 10;
        if n == 0 {
            break;
        }
    }
    out[at..end].reverse();
    end
}

fn quote(req: &[u8], catalog: &[i64], out: &mut [u8]) -> i64 {
    let tokens: [&[u8]; 3] = [
        b"GET /v1/quote/",
        b"?qty=",
        b" HTTP/1.1\r\nHost: localhost\r\nAccept: application/json\r\nX-Request-ID: ",
    ];
    let mut fields = [0i64; 3];
    let mut i = 0;
    for (k, token) in tokens.iter().enumerate() {
        if !req[i..].starts_with(token) {
            return -400;
        }
        i += token.len();
        let start = i;
        let mut value = 0;
        while i < req.len() && req[i].is_ascii_digit() {
            if i - start >= 9 {
                return -400;
            }
            value = value * 10 + i64::from(req[i] - b'0');
            i += 1;
        }
        if value == 0 {
            return -400;
        }
        fields[k] = value;
    }
    if &req[i..] != b"\r\n\r\n" || fields[1] > 99 {
        return -400;
    }
    let [sku, qty, serial] = fields;
    let index = (sku as usize - 1) * 2;
    if index + 1 >= catalog.len() {
        return -404;
    }
    let price = catalog[index];
    let stock = catalog[index + 1];
    let mut p = 0;
    macro_rules! append {
        ($s:expr) => {{
            let text = $s;
            out[p..p + text.len()].copy_from_slice(text);
            p += text.len();
        }};
    }
    append!(b"{\"request_id\":");
    p = decimal(out, p, serial);
    append!(b",\"sku\":");
    p = decimal(out, p, sku);
    append!(b",\"quantity\":");
    p = decimal(out, p, qty);
    append!(b",\"unit_cents\":");
    p = decimal(out, p, price);
    append!(b",\"total_cents\":");
    p = decimal(out, p, price * qty);
    append!(b",\"stock\":");
    p = decimal(out, p, stock);
    append!(b",\"available\":");
    if qty <= stock {
        append!(b"true}\n");
    } else {
        append!(b"false}\n");
    }
    p as i64
}

// The transport supplies nonoverlapping buffers valid for this call.
#[no_mangle]
pub unsafe extern "C" fn service(
    req: *const u8,
    size: usize,
    catalog: *const i64,
    count: usize,
    out: *mut u8,
    capacity: usize,
) -> i64 {
    quote(
        std::slice::from_raw_parts(req, size),
        std::slice::from_raw_parts(catalog, count),
        std::slice::from_raw_parts_mut(out, capacity),
    )
}
