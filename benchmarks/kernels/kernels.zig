const std = @import("std");
const N = 1048576;
const gpa = std.heap.smp_allocator;
noinline fn loop() i64 { var x: i64 = 42; var s: i64 = 0; for (0..20000000) |_| { x = @rem(x * 16807, 2147483647); if (@rem(x, 2) == 0) { s += @rem(x, 7); } else { s ^= @divTrunc(x, 8); } } return s; }
fn tak(x: i64, y: i64, z: i64) i64 { return if (y < x) tak(tak(x - 1, y, z), tak(y - 1, z, x), tak(z - 1, x, y)) else z; }
fn fib(n: i64) i64 { return if (n < 2) n else fib(n - 1) + fib(n - 2); }
fn mem(src: []const u8, dst: []u8) i64 { var t: i64 = 0; for (0..100) |i| { @memcpy(dst, src); dst[N - 1 - i] = 1; t += @intCast(std.mem.indexOfScalar(u8, dst, 1).?); if (std.mem.eql(u8, dst, src)) t += 1; } return t; }
fn churn() !i64 { var v: [1024][]u8 = undefined; for (&v) |*p| p.* = try gpa.alloc(u8, 0); var t: i64 = 0;
    for (0..1000000) |i| { const s = try std.fmt.allocPrint(gpa, "key-{d}", .{i}); gpa.free(v[i % 1024]); v[i % 1024] = s; t += @intCast(v[i * 7 % 1024].len); } for (v) |p| gpa.free(p); return t; }
fn b64(src: []const u8) !i64 { const e = std.base64.standard.Encoder; const o = try gpa.alloc(u8, e.calcSize(src.len)); defer gpa.free(o); const s = e.encode(o, src); return @as(i64, @intCast(s.len)) + s[s.len / 2]; }
pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator()); const k = args[1]; const reps = try std.fmt.parseInt(usize, args[2], 10);
    const big = try std.fmt.parseInt(i64, "32", 10);
    const src = try gpa.alloc(u8, N); const dst = try gpa.alloc(u8, N); for (src, 0..) |*p, i| p.* = "0123456789abcdef"[i % 16];
    var out: []u8 = try gpa.alloc(u8, 0);
    for (0..reps) |_| { const t = std.Io.Timestamp.now(init.io, .awake); var buf: [128]u8 = undefined; var o: []const u8 = undefined; var x: ?i64 = null;
        var hex: [40]u8 = undefined;
        if (std.mem.eql(u8, k, "sha1")) { var h: [20]u8 = undefined; std.crypto.hash.Sha1.hash(src, &h, .{}); hex = std.fmt.bytesToHex(h, .lower); o = &hex; }
        else if (std.mem.eql(u8, k, "loop")) { x = loop(); } else if (std.mem.eql(u8, k, "tak")) { x = tak(24, 16, 8); } else if (std.mem.eql(u8, k, "fib")) { x = fib(big); }
        else if (std.mem.eql(u8, k, "mem")) { x = mem(src, dst); } else if (std.mem.eql(u8, k, "churn")) { x = try churn(); } else { x = try b64(src); }
        const d = t.durationTo(std.Io.Timestamp.now(init.io, .awake)).nanoseconds;
        const line = if (x) |n| try std.fmt.bufPrint(&buf, "{d} {d}\n", .{ n, d }) else try std.fmt.bufPrint(&buf, "{s} {d}\n", .{ o, d });
        const more = try std.mem.concat(gpa, u8, &.{ out, line }); gpa.free(out); out = more; }
    try std.Io.File.stdout().writeStreamingAll(init.io, out);
}
