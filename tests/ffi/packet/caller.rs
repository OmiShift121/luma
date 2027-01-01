#![no_std]

use core::mem::{offset_of, size_of, transmute};

#[repr(C)]
struct Summary {
    count: u32,
    tag: u16,
    version: u8,
    reserved: u8,
    score: i64,
}

const _: () = {
    assert!(size_of::<Summary>() == 16);
    assert!(offset_of!(Summary, tag) == 4);
    assert!(offset_of!(Summary, version) == 6);
    assert!(offset_of!(Summary, reserved) == 7);
    assert!(offset_of!(Summary, score) == 8);
};

extern "C" {
    fn summarize(data: i64, size: i64, result: i64, capacity: i64) -> i64;
}

/// The Luma caller passes the address of its two-argument C ABI function.
#[no_mangle]
pub unsafe extern "C" fn invoke(callback: i64, value: i64, bias: i64) -> i64 {
    let adjust: extern "C" fn(i64, i64) -> i64 = unsafe { transmute(callback as usize) };
    adjust(value, bias).wrapping_add(13)
}

#[no_mangle]
pub extern "C" fn probe() -> i32 {
    let bytes = [1u8, 0, 128, 255];
    let mut out = Summary {
        count: 0,
        tag: 0,
        version: 0,
        reserved: 0xa5,
        score: 0,
    };
    let data = bytes.as_ptr() as i64;
    let result = &mut out as *mut Summary as i64;
    let capacity = size_of::<Summary>() as i64;
    // The bridge rejects invalid lengths before touching either buffer.
    unsafe {
        if summarize(data, 4, result, capacity - 1) != -1
            || summarize(0, 1, result, capacity) != -1
            || out.count != 0
            || out.tag != 0
            || out.version != 0
            || out.score != 0
        {
            return 1;
        }
        if summarize(data, bytes.len() as i64, result, capacity) != 0
            || out.count != 4
            || out.tag != 0x1234
            || out.version != 1
            || out.reserved != 0xa5
            || out.score != (1 << 32) + 384 + 13
        {
            return 2;
        }
        if summarize(0, 0, result, capacity) != 0
            || out.count != 0
            || out.reserved != 0xa5
            || out.score != (1 << 32) + 13
        {
            return 3;
        }
    }
    0
}
