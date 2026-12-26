# Memory Safety in Luma

Use `const` when a binding should stay fixed. Use `let` when you need to change it.

```ts
const num = 1;    // Safe and immutable
let x = 1;        // Safe and mutable
x = x + 1;        // OK
```

The compiler rejects assignments to `num` and writes through a `readonly T[]` slice. If you need to change `num`, declare it with `let`.

## Opting into `unsafe`
When talking directly to hardware registers, VGA video memory, kernel pointers, or C/Rust `.so`/`.dll` libraries, opt in explicitly:

```ts
function writeHardware(addr: i64, val: i64) {
    unsafe {
        memWrite(addr, val);
    }
}
```

You can also mark variables explicitly as `unsafe const` or `unsafe let` when storing raw addresses:
```ts
unsafe const vga = 0xB8000;
unsafe {
    memWrite(vga, 0x0F48);
}
```
Attempting to touch `vga` or call `memRead`/`memWrite` outside `unsafe { ... }` is rejected immediately at compile time.
