const std = @import("std");
const linux = std.os.linux;
const gpa = std.heap.smp_allocator;
fn now() i64 { var t: linux.timespec = undefined; _ = linux.clock_gettime(.MONOTONIC, &t); return @as(i64, t.sec) * 1000000000 + t.nsec; }
fn rss() i64 { var b: [128]u8 = undefined; const fd: i32 = @intCast(linux.open("/proc/self/statm", .{}, 0)); const n = linux.read(fd, &b, 128); _ = linux.close(fd); var it = std.mem.tokenizeScalar(u8, b[0..n], ' '); _ = it.next(); return (std.fmt.parseInt(i64, it.next().?, 10) catch 0) * 4; }
fn run(op: []const u8, a: [:0]u8, b: []u8, n: usize) !i64 {
    const loops = (1 << 26) / (n + 64); var t: i64 = 0; const keep = std.mem.doNotOptimizeAway; const is = std.mem.eql;
    if (is(u8, op, "memcpy")) { for (0..loops) |i| { a[0] = @truncate(i); keep(a.ptr); @memcpy(b[0..n], a[0..n]); keep(b.ptr); t += b[0]; } }
    else if (is(u8, op, "memmove")) { for (0..loops) |i| { a[0] = @truncate(i); keep(a.ptr); @memmove(a.ptr[1 .. n + 1], a[0..n]); keep(a.ptr); t += a[1]; } }
    else if (is(u8, op, "memcmp")) { @memcpy(b[0..n], a[0..n]); b[n - 1] = 'y'; for (0..loops) |_| { keep(a.ptr); t += @intFromBool(std.mem.order(u8, a[0..n], b[0..n]) == .lt); } }
    else if (is(u8, op, "strlen")) { for (0..loops) |_| { keep(a.ptr); t += @intCast(std.mem.len(a.ptr)); } }
    else if (is(u8, op, "memmem")) { @memcpy(a[n - 4 .. n], "abcd"); for (0..loops) |_| { keep(a.ptr); t += @intCast(std.mem.find(u8, a[0..n], "abcd").?); } }
    else if (is(u8, op, "sha1")) { var h: [20]u8 = undefined; std.crypto.hash.Sha1.hash(a[0..n], &h, .{}); for (h) |x| t = @rem(t * 31, 1000000007) + x; }
    else if (is(u8, op, "base64")) { const s = std.base64.standard.Encoder.encode(b, a[0..n]); t = @as(i64, @intCast(s.len)) + s[s.len / 2]; }
    else { var p: [1024]?[]u8 = @splat(null); var x: i64 = 1; for (0..200000) |_| { x = @rem(x * 1103515245 + 12345, 2147483648); const j: usize = @intCast(@rem(@divTrunc(x, 65536), 1024)); const s: usize = @intCast(16 + @rem(@divTrunc(x, 256), 3000));
            if (p[j]) |q| { if (@rem(@divTrunc(x, 4194304), 4) == 0) { p[j] = try gpa.realloc(q, q.len + s); t += p[j].?[0]; } else { gpa.free(q); p[j] = null; } } else { const m = try gpa.alloc(u8, s); @memset(m, 0); m[0] = 1; p[j] = m; t += @intCast(s); } } for (p) |q| if (q) |m| gpa.free(m); }
    return t;
}
fn serve(port: u16) void {
    const one: i32 = 1; const opt = std.mem.asBytes(&one); const l: i32 = @intCast(linux.socket(2, 2049, 0)); _ = linux.setsockopt(l, 1, 2, opt, 4);
    var a: [16]u8 align(8) = @splat(0); a[0] = 2; a[2] = @intCast(port >> 8); a[3] = @truncate(port); a[4] = 127; a[7] = 1; if (linux.bind(l, @ptrCast(&a), 16) != 0 or linux.listen(l, 1024) != 0) return;
    const ep: i32 = @intCast(linux.epoll_create1(0)); var e: linux.epoll_event = .{ .events = 1, .data = .{ .fd = l } }; _ = linux.epoll_ctl(ep, 1, l, &e); _ = linux.write(1, "ready\n", 6); var ev: [256]linux.epoll_event = undefined; const b = gpa.alloc(u8, 65536) catch return;
    while (true) { const n: isize = @bitCast(linux.epoll_wait(ep, &ev, 256, -1)); if (n < 0) continue; for (ev[0..@intCast(n)]) |x| { const fd = x.data.fd; if (fd == l) { while (true) { const k: isize = @bitCast(linux.accept4(l, null, null, 2048)); if (k < 0) break; _ = linux.setsockopt(@intCast(k), 6, 1, opt, 4); e = .{ .events = 1, .data = .{ .fd = @intCast(k) } }; _ = linux.epoll_ctl(ep, 1, @intCast(k), &e); } }
            else { const r: isize = @bitCast(linux.recvfrom(fd, b.ptr, 65536, 0, null, null)); if (r <= 0) { if (r != -11) _ = linux.close(fd); } else { var at: usize = 0; while (at < r) { const w: isize = @bitCast(linux.sendto(fd, b.ptr + at, @as(usize, @intCast(r)) - at, 16384, null, 0)); if (w > 0) { at += @intCast(w); } else if (w != -11) break; } } } } }
}
pub fn main(init: std.process.Init) !void {
    const v = try init.minimal.args.toSlice(init.arena.allocator()); const n = try std.fmt.parseInt(usize, v[2], 10); var buf: [64]u8 = undefined;
    if (std.mem.eql(u8, v[1], "serve")) return serve(@intCast(n));
    if (std.mem.eql(u8, v[1], "rss")) { const p = try gpa.alloc([]u8, 32768); for (p) |*q| { q.* = try gpa.alloc(u8, 2048); @memset(q.*, 0); } const r = rss(); for (p) |q| gpa.free(q); const s = try std.fmt.bufPrint(&buf, "{d} {d}\n", .{ r, rss() }); _ = linux.write(1, s.ptr, s.len); return; }
    const a = try gpa.allocSentinel(u8, n + 64, 0); const b = try gpa.alloc(u8, n * 4 / 3 + 65);
    for (0..try std.fmt.parseInt(usize, v[3], 10)) |_| { @memset(a[0..n], 'x'); a[n] = 0; @memset(b[0..n], 'x'); const t = now(); const s = try run(v[1], a, b, n); const d = now() - t; const o = try std.fmt.bufPrint(&buf, "{d} {d}\n", .{ s, d }); _ = linux.write(1, o.ptr, o.len); }
}
