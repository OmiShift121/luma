# Boxes

How many boxes will fit a shipment? Give the number of items first, then
the capacity of a single box. All items occupy one slot. Every box has the
same capacity. The program prints the smallest number of boxes needed.

From this directory, with the full Luma compiler on your PATH, run

```sh
luma check
luma test
luma run -- 17 8
luma build --release
./build/release/boxes 16 8
```

The first shipment needs three boxes. The second fits into two.

## Try a boundary case

A first attempt always reserved an extra box for leftover items.
The test `exactFit` caught this bug. To reproduce it, replace the last
three lines inside `boxesNeeded` in `src/packing.lm` with

```ts
    return ok(items / capacity + 1);
```

Run `luma run -- 16 8`. It prints `3` even though two boxes hold all 16
items. The same mistake gives an empty shipment one box. Undo that edit
and run `luma test` again. All six tests should pass.

The fixed version uses `items % capacity` to find how many items are left
after filling whole boxes. Adding one only for a nonzero remainder also
works when the item count is the largest signed 64-bit integer.

## Invalid input

Use a nonnegative item count and a positive capacity. Both numbers must
fit into `i64`. Invalid arguments print a reason and exit with status 2.
For example, `luma run -- 5 0` prints `capacity must be positive`.
Use `echo "$?"` immediately afterward to see the exit status.
