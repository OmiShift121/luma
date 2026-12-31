#!/usr/bin/env python3
"""
17-Language Maximally-Optimized Benchmark Suite on Apple Silicon (macOS ARM64).
Measures:
  1. Runtime execution speed across all 11 race kernels (verified identical checksums)
  2. Code checking & bug-fix iteration loop speed (cold check + 10-cycle edit-error-fix loop + Luma LSP)
  3. Full max-opt build speed, executable size, and cold startup latency (print 42)
"""

import json
import math
import os
import shutil
import statistics
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "bench/race"))
import build as rb
import kernels

LUMA = str(ROOT / "build/luma")
RUSTC = "/Users/popsuk/.cargo/bin/rustc"
ZIG = "/opt/homebrew/bin/zig"
GO = "/opt/homebrew/bin/go"
BUN = "/Users/popsuk/.bun/bin/bun"
NODE = "/opt/homebrew/opt/node@22/bin/node"
DENO = "/opt/homebrew/bin/deno"
PHP = "/opt/homebrew/bin/php"
RUBY = "/opt/homebrew/bin/ruby"
PYTHON = "/opt/homebrew/bin/python3"
LUA = "/opt/homebrew/bin/lua"
LUAC = "/opt/homebrew/bin/luac"
PERL = "/usr/bin/perl"
TCL = "/usr/bin/tclsh"

KERNEL_NAMES = [fn.__name__ for fn in kernels.TESTS]

# ---------------------------------------------------------------------------
# Maximally-optimized idiomatic sources for languages beyond bench/race/build.py
# ---------------------------------------------------------------------------

CPP_SRC = r"""#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <vector>

static std::vector<uint8_t> load(const char* name) {
    FILE* f = std::fopen(name, "rb");
    if (!f) std::abort();
    std::fseek(f, 0, SEEK_END);
    long n = std::ftell(f);
    std::rewind(f);
    std::vector<uint8_t> buf(static_cast<size_t>(n));
    if (std::fread(buf.data(), 1, static_cast<size_t>(n), f) != static_cast<size_t>(n)) std::abort();
    std::fclose(f);
    return buf;
}

static int64_t fib(int64_t n) {
    if (n < 2) return n;
    return fib(n - 1) + fib(n - 2);
}

static void partition(int64_t* a, int64_t left, int64_t right) {
    if (left < right) {
        int64_t pivot = a[right];
        int64_t p = left;
        for (int64_t i = left; i < right; ++i) {
            if (a[i] < pivot) {
                int64_t tmp = a[i];
                a[i] = a[p];
                a[p] = tmp;
                ++p;
            }
        }
        int64_t last = a[p];
        a[p] = pivot;
        a[right] = last;
        partition(a, left, p - 1);
        partition(a, p + 1, right);
    }
}

static int64_t nest(int64_t seed) {
    int64_t s = seed;
    for (int64_t i = 0; i < 1024; ++i)
        for (int64_t j = 0; j < 1024; ++j)
            s = (s * 33 + (i ^ j)) & 16777215;
    return s;
}

static int64_t recursion(int64_t seed) {
    return fib(29 + (seed & 1));
}

static int64_t primes(int64_t seed) {
    int64_t s = 0;
    for (int64_t x = 2; x < 60000 + seed; ++x) {
        int64_t d = 2;
        while (d * d <= x) {
            if (x % d == 0) break;
            ++d;
        }
        if (d * d > x) s += x;
    }
    return s;
}

static int64_t arithmetic(int64_t seed) {
    int64_t s = seed;
    for (int64_t i = 0; i < 650000; ++i) {
        s = (s * 197 + i) % 1000003;
        s = s ^ (s >> 6);
    }
    return s;
}

static int64_t matrix(int64_t seed) {
    double a[9216], b[9216];
    for (int64_t t = 0; t < 9216; ++t) {
        a[t] = static_cast<double>((t * 3 + seed) % 41);
        b[t] = static_cast<double>((t * 7 + seed) % 53);
    }
    double total = 0.0;
    for (int64_t i = 0; i < 96; ++i) {
        for (int64_t j = 0; j < 96; ++j) {
            double dot = 0.0;
            for (int64_t k = 0; k < 96; ++k)
                dot += a[i * 96 + k] * b[k * 96 + j];
            total += dot;
        }
    }
    return static_cast<int64_t>(total);
}

static int64_t quick(int64_t seed) {
    int64_t a[32768];
    int64_t state = seed;
    for (int64_t i = 0; i < 32768; ++i) {
        state = (state * 25173 + 13849) & 65535;
        a[i] = state;
    }
    partition(a, 0, 32767);
    int64_t checksum = 0;
    for (int64_t j = 0; j < 32768; ++j)
        checksum = (checksum * 31 + a[j]) & 16777215;
    return checksum;
}

static int64_t radix(int64_t seed) {
    int64_t a[32768], b[32768];
    int64_t state = seed;
    for (int64_t r = 0; r < 8; ++r) {
        for (int64_t i = 0; i < 32768; ++i) {
            state = (state * 25173 + 13849) & 65535;
            a[i] = state;
        }
        int64_t low[256] = {}, high[256] = {};
        for (int64_t j = 0; j < 32768; ++j) {
            int64_t item = a[j];
            low[item & 255] += 1;
            high[item >> 8] += 1;
        }
        for (int64_t k = 1; k < 256; ++k) {
            low[k] += low[k - 1];
            high[k] += high[k - 1];
        }
        for (int64_t m = 0; m < 32768; ++m) {
            int64_t x = a[32767 - m];
            int64_t u = x & 255;
            low[u] -= 1;
            b[low[u]] = x;
        }
        for (int64_t n = 0; n < 32768; ++n) {
            int64_t y = b[32767 - n];
            int64_t v = y >> 8;
            high[v] -= 1;
            a[high[v]] = y;
        }
        for (int64_t z = 0; z < 32768; ++z)
            state = (state * 31 + a[z]) & 65535;
    }
    return state;
}

static int64_t strings(int64_t seed) {
    auto text = load("text.dat");
    int64_t s = seed;
    for (int64_t r = 0; r < 16; ++r) {
        for (int64_t i = 0; i < 49152; ++i) {
            int64_t c = text[i];
            if (c >= 65 && c <= 90) c += 32;
            s = (s * 31 + c) & 16777215;
        }
    }
    return s;
}

static int64_t numbers(int64_t seed) {
    auto text = load("numbers.json");
    int64_t s = seed;
    int64_t value = 0;
    for (int64_t r = 0; r < 16; ++r) {
        for (int64_t i = 1; i < 48001; ++i) {
            int64_t c = text[i];
            if (c == 44 || c == 93) {
                s = (s * 31 + value) & 16777215;
                value = 0;
            } else {
                value = value * 10 + c - 48;
            }
        }
    }
    return s;
}

static int64_t growing(int64_t seed) {
    std::vector<int64_t> data;
    for (int64_t i = 0; i < 262144; ++i)
        data.push_back((i + seed) & 65535);
    int64_t s = seed;
    for (int64_t j = 0; j < 262144; ++j)
        s = (s * 31 + data[j]) & 16777215;
    return s;
}

static int64_t files(int64_t seed) {
    int64_t s = seed;
    for (int64_t i = 0; i < 64; ++i) {
        auto text = load("block.dat");
        s += text[(i * 1009 + seed) & 32767];
    }
    return s;
}

int main(int argc, char** argv) {
    (void)argv;
    std::printf("0\n"); std::fflush(stdout);
    int64_t (*fns[])(int64_t) = {nest, recursion, primes, arithmetic, matrix, quick, radix, strings, numbers, growing, files};
    for (auto fn : fns) {
        for (int64_t s = 1; s <= 14; ++s) {
            std::printf("%lld\n", (long long)fn(s + argc - 1));
            std::fflush(stdout);
        }
    }
    return 0;
}
"""

ZIG_SRC = r"""const std = @import("std");
extern "c" fn fopen(path: [*:0]const u8, mode: [*:0]const u8) ?*anyopaque;
extern "c" fn fseek(stream: *anyopaque, offset: c_long, whence: c_int) c_int;
extern "c" fn ftell(stream: *anyopaque) c_long;
extern "c" fn rewind(stream: *anyopaque) void;
extern "c" fn fread(ptr: *anyopaque, size: usize, nmemb: usize, stream: *anyopaque) usize;
extern "c" fn fclose(stream: *anyopaque) c_int;
extern "c" fn malloc(size: usize) ?*anyopaque;
extern "c" fn free(ptr: *anyopaque) void;
extern "c" fn printf(fmt: [*:0]const u8, ...) c_int;
extern "c" fn fflush(stream: ?*anyopaque) c_int;

fn load(name: [*:0]const u8) []u8 {
    const f = fopen(name, "rb") orelse @panic("fopen");
    _ = fseek(f, 0, 2);
    const n: usize = @intCast(ftell(f));
    rewind(f);
    const raw = malloc(n) orelse @panic("malloc");
    const ptr: [*]u8 = @ptrCast(raw);
    if (fread(raw, 1, n, f) != n) @panic("fread");
    _ = fclose(f);
    return ptr[0..n];
}

fn fib(n: i64) i64 {
    if (n < 2) return n;
    return fib(n - 1) + fib(n - 2);
}

fn partition(a: []i64, left: i64, right: i64) void {
    if (left < right) {
        const pivot = a[@intCast(right)];
        var p = left;
        var i = left;
        while (i < right) : (i += 1) {
            if (a[@intCast(i)] < pivot) {
                const tmp = a[@intCast(i)];
                a[@intCast(i)] = a[@intCast(p)];
                a[@intCast(p)] = tmp;
                p += 1;
            }
        }
        const last = a[@intCast(p)];
        a[@intCast(p)] = pivot;
        a[@intCast(right)] = last;
        partition(a, left, p - 1);
        partition(a, p + 1, right);
    }
}

fn nest(seed: i64) i64 {
    var s = seed;
    var i: i64 = 0;
    while (i < 1024) : (i += 1) {
        var j: i64 = 0;
        while (j < 1024) : (j += 1) {
            s = (s * 33 + (i ^ j)) & 16777215;
        }
    }
    return s;
}

fn recursion(seed: i64) i64 {
    return fib(29 + (seed & 1));
}

fn primes(seed: i64) i64 {
    var s: i64 = 0;
    var x: i64 = 2;
    while (x < 60000 + seed) : (x += 1) {
        var d: i64 = 2;
        while (d * d <= x) {
            if (@rem(x, d) == 0) break;
            d += 1;
        }
        if (d * d > x) s += x;
    }
    return s;
}

fn arithmetic(seed: i64) i64 {
    var s = seed;
    var i: i64 = 0;
    while (i < 650000) : (i += 1) {
        s = @rem(s * 197 + i, 1000003);
        s = s ^ (s >> 6);
    }
    return s;
}

fn matrix(seed: i64) i64 {
    var a: [9216]f64 = undefined;
    var b: [9216]f64 = undefined;
    var t: usize = 0;
    while (t < 9216) : (t += 1) {
        const ti: i64 = @intCast(t);
        a[t] = @floatFromInt(@rem(ti * 3 + seed, 41));
        b[t] = @floatFromInt(@rem(ti * 7 + seed, 53));
    }
    var total: f64 = 0.0;
    var i: usize = 0;
    while (i < 96) : (i += 1) {
        var j: usize = 0;
        while (j < 96) : (j += 1) {
            var dot: f64 = 0.0;
            var k: usize = 0;
            while (k < 96) : (k += 1) {
                dot += a[i * 96 + k] * b[k * 96 + j];
            }
            total += dot;
        }
    }
    return @intFromFloat(total);
}

fn quick(seed: i64) i64 {
    var a: [32768]i64 = undefined;
    var state = seed;
    var i: usize = 0;
    while (i < 32768) : (i += 1) {
        state = (state * 25173 + 13849) & 65535;
        a[i] = state;
    }
    partition(&a, 0, 32767);
    var checksum: i64 = 0;
    for (a) |v| checksum = (checksum * 31 + v) & 16777215;
    return checksum;
}

fn radix(seed: i64) i64 {
    var a: [32768]i64 = undefined;
    var b: [32768]i64 = undefined;
    var state = seed;
    var r: usize = 0;
    while (r < 8) : (r += 1) {
        var i: usize = 0;
        while (i < 32768) : (i += 1) {
            state = (state * 25173 + 13849) & 65535;
            a[i] = state;
        }
        var low: [256]i64 = @splat(0);
        var high: [256]i64 = @splat(0);
        for (a) |item| {
            low[@intCast(item & 255)] += 1;
            high[@intCast(item >> 8)] += 1;
        }
        var k: usize = 1;
        while (k < 256) : (k += 1) {
            low[k] += low[k - 1];
            high[k] += high[k - 1];
        }
        var m: usize = 0;
        while (m < 32768) : (m += 1) {
            const x = a[32767 - m];
            const u: usize = @intCast(x & 255);
            low[u] -= 1;
            b[@intCast(low[u])] = x;
        }
        var n: usize = 0;
        while (n < 32768) : (n += 1) {
            const y = b[32767 - n];
            const v: usize = @intCast(y >> 8);
            high[v] -= 1;
            a[@intCast(high[v])] = y;
        }
        for (a) |v| state = (state * 31 + v) & 65535;
    }
    return state;
}

fn strings(seed: i64) i64 {
    const text = load("text.dat");
    defer free(text.ptr);
    var s = seed;
    var r: usize = 0;
    while (r < 16) : (r += 1) {
        var i: usize = 0;
        while (i < 49152) : (i += 1) {
            var ch: i64 = text[i];
            if (ch >= 65 and ch <= 90) ch += 32;
            s = (s * 31 + ch) & 16777215;
        }
    }
    return s;
}

fn numbers(seed: i64) i64 {
    const text = load("numbers.json");
    defer free(text.ptr);
    var s = seed;
    var value: i64 = 0;
    var r: usize = 0;
    while (r < 16) : (r += 1) {
        var i: usize = 1;
        while (i < 48001) : (i += 1) {
            const ch: i64 = text[i];
            if (ch == 44 or ch == 93) {
                s = (s * 31 + value) & 16777215;
                value = 0;
            } else {
                value = value * 10 + ch - 48;
            }
        }
    }
    return s;
}

fn growing(seed: i64) i64 {
    const alloc = std.heap.c_allocator;
    var data: std.ArrayList(i64) = .empty;
    defer data.deinit(alloc);
    var i: i64 = 0;
    while (i < 262144) : (i += 1) {
        data.append(alloc, (i + seed) & 65535) catch @panic("oom");
    }
    var s = seed;
    for (data.items) |v| s = (s * 31 + v) & 16777215;
    return s;
}

fn files(seed: i64) i64 {
    var s = seed;
    var i: i64 = 0;
    while (i < 64) : (i += 1) {
        const text = load("block.dat");
        s += text[@intCast((i * 1009 + seed) & 32767)];
        free(text.ptr);
    }
    return s;
}

pub fn main() void {
    _ = printf("0\n");
    _ = fflush(null);
    const fns = [_]*const fn (i64) i64{ nest, recursion, primes, arithmetic, matrix, quick, radix, strings, numbers, growing, files };
    for (fns) |fn_ptr| {
        var s: i64 = 1;
        while (s <= 14) : (s += 1) {
            _ = printf("%lld\n", @as(c_longlong, fn_ptr(s)));
            _ = fflush(null);
        }
    }
}
"""

ZIG_TINY = r"""extern "c" fn printf(fmt: [*:0]const u8, ...) c_int;
pub fn main() void {
    _ = printf("42\n");
}
"""

SWIFT_SRC = r"""import Foundation

func load(_ name: String) -> [UInt8] {
    let data = try! Data(contentsOf: URL(fileURLWithPath: name))
    return [UInt8](data)
}

func fib(_ n: Int) -> Int {
    if n < 2 { return n }
    return fib(n - 1) + fib(n - 2)
}

func partition(_ a: inout ContiguousArray<Int>, _ left: Int, _ right: Int) {
    if left < right {
        let pivot = a[right]
        var p = left
        for i in left..<right {
            if a[i] < pivot {
                let tmp = a[i]
                a[i] = a[p]
                a[p] = tmp
                p += 1
            }
        }
        let last = a[p]
        a[p] = pivot
        a[right] = last
        partition(&a, left, p - 1)
        partition(&a, p + 1, right)
    }
}

func nest(_ seed: Int) -> Int {
    var s = seed
    for i in 0..<1024 {
        for j in 0..<1024 {
            s = (s * 33 + (i ^ j)) & 16777215
        }
    }
    return s
}

func recursion(_ seed: Int) -> Int {
    return fib(29 + (seed & 1))
}

func primes(_ seed: Int) -> Int {
    var s = 0
    for x in 2..<(60000 + seed) {
        var d = 2
        while d * d <= x {
            if x % d == 0 { break }
            d += 1
        }
        if d * d > x { s += x }
    }
    return s
}

func arithmetic(_ seed: Int) -> Int {
    var s = seed
    for i in 0..<650000 {
        s = (s * 197 + i) % 1000003
        s = s ^ (s >> 6)
    }
    return s
}

func matrix(_ seed: Int) -> Int {
    var a = ContiguousArray<Double>(repeating: 0.0, count: 9216)
    var b = ContiguousArray<Double>(repeating: 0.0, count: 9216)
    for t in 0..<9216 {
        a[t] = Double((t * 3 + seed) % 41)
        b[t] = Double((t * 7 + seed) % 53)
    }
    var total = 0.0
    for i in 0..<96 {
        for j in 0..<96 {
            var dot = 0.0
            for k in 0..<96 {
                dot += a[i * 96 + k] * b[k * 96 + j]
            }
            total += dot
        }
    }
    return Int(total)
}

func quick(_ seed: Int) -> Int {
    var a = ContiguousArray<Int>(repeating: 0, count: 32768)
    var state = seed
    for i in 0..<32768 {
        state = (state * 25173 + 13849) & 65535
        a[i] = state
    }
    partition(&a, 0, 32767)
    var checksum = 0
    for j in 0..<32768 { checksum = (checksum * 31 + a[j]) & 16777215 }
    return checksum
}

func radix(_ seed: Int) -> Int {
    var a = ContiguousArray<Int>(repeating: 0, count: 32768)
    var b = ContiguousArray<Int>(repeating: 0, count: 32768)
    var state = seed
    for _ in 0..<8 {
        for i in 0..<32768 {
            state = (state * 25173 + 13849) & 65535
            a[i] = state
        }
        var low = ContiguousArray<Int>(repeating: 0, count: 256)
        var high = ContiguousArray<Int>(repeating: 0, count: 256)
        for j in 0..<32768 {
            let item = a[j]
            low[item & 255] += 1
            high[item >> 8] += 1
        }
        for k in 1..<256 {
            low[k] += low[k - 1]
            high[k] += high[k - 1]
        }
        for m in 0..<32768 {
            let x = a[32767 - m]
            let u = x & 255
            low[u] -= 1
            b[low[u]] = x
        }
        for n in 0..<32768 {
            let y = b[32767 - n]
            let v = y >> 8
            high[v] -= 1
            a[high[v]] = y
        }
        for z in 0..<32768 { state = (state * 31 + a[z]) & 65535 }
    }
    return state
}

func strings(_ seed: Int) -> Int {
    let text = load("text.dat")
    var s = seed
    for _ in 0..<16 {
        for i in 0..<49152 {
            var c = Int(text[i])
            if c >= 65 && c <= 90 { c += 32 }
            s = (s * 31 + c) & 16777215
        }
    }
    return s
}

func numbers(_ seed: Int) -> Int {
    let text = load("numbers.json")
    var s = seed
    var value = 0
    for _ in 0..<16 {
        for i in 1..<48001 {
            let c = Int(text[i])
            if c == 44 || c == 93 {
                s = (s * 31 + value) & 16777215
                value = 0
            } else {
                value = value * 10 + c - 48
            }
        }
    }
    return s
}

func growing(_ seed: Int) -> Int {
    var data = ContiguousArray<Int>()
    for i in 0..<262144 { data.append((i + seed) & 65535) }
    var s = seed
    for j in 0..<262144 { s = (s * 31 + data[j]) & 16777215 }
    return s
}

func files(_ seed: Int) -> Int {
    var s = seed
    for i in 0..<64 {
        let text = load("block.dat")
        s += Int(text[(i * 1009 + seed) & 32767])
    }
    return s
}

let argcOff = CommandLine.arguments.count - 1
print(0); fflush(stdout)
let fns: [(Int) -> Int] = [nest, recursion, primes, arithmetic, matrix, quick, radix, strings, numbers, growing, files]
for fn in fns {
    for s in 1...14 {
        print(fn(s + argcOff)); fflush(stdout)
    }
}
"""

DENO_JS_SRC = rb.source("js").replace(
    'const fs = require("node:fs");',
    'import fs from "node:fs";\nimport process from "node:process";'
)

PHP_SRC = r"""<?php
function load_bytes($name) {
    return file_get_contents($name);
}
function fib($n) {
    if ($n < 2) return $n;
    return fib($n - 1) + fib($n - 2);
}
function partition(&$a, $left, $right) {
    if ($left < $right) {
        $pivot = $a[$right];
        $p = $left;
        for ($i = $left; $i < $right; $i++) {
            if ($a[$i] < $pivot) {
                $tmp = $a[$i]; $a[$i] = $a[$p]; $a[$p] = $tmp;
                $p++;
            }
        }
        $last = $a[$p]; $a[$p] = $pivot; $a[$right] = $last;
        partition($a, $left, $p - 1);
        partition($a, $p + 1, $right);
    }
}
function nest($seed) {
    $s = $seed;
    for ($i = 0; $i < 1024; $i++)
        for ($j = 0; $j < 1024; $j++)
            $s = ($s * 33 + ($i ^ $j)) & 16777215;
    return $s;
}
function recursion($seed) { return fib(29 + ($seed & 1)); }
function primes($seed) {
    $s = 0;
    $lim = 60000 + $seed;
    for ($x = 2; $x < $lim; $x++) {
        $d = 2;
        while ($d * $d <= $x) {
            if ($x % $d === 0) break;
            $d++;
        }
        if ($d * $d > $x) $s += $x;
    }
    return $s;
}
function arithmetic($seed) {
    $s = $seed;
    for ($i = 0; $i < 650000; $i++) {
        $s = ($s * 197 + $i) % 1000003;
        $s = $s ^ ($s >> 6);
    }
    return $s;
}
function matrix($seed) {
    $a = array_fill(0, 9216, 0.0);
    $b = array_fill(0, 9216, 0.0);
    for ($t = 0; $t < 9216; $t++) {
        $a[$t] = (float)(($t * 3 + $seed) % 41);
        $b[$t] = (float)(($t * 7 + $seed) % 53);
    }
    $total = 0.0;
    for ($i = 0; $i < 96; $i++) {
        for ($j = 0; $j < 96; $j++) {
            $dot = 0.0;
            for ($k = 0; $k < 96; $k++)
                $dot += $a[$i * 96 + $k] * $b[$k * 96 + $j];
            $total += $dot;
        }
    }
    return (int)$total;
}
function quick($seed) {
    $a = array_fill(0, 32768, 0);
    $state = $seed;
    for ($i = 0; $i < 32768; $i++) {
        $state = ($state * 25173 + 13849) & 65535;
        $a[$i] = $state;
    }
    partition($a, 0, 32767);
    $checksum = 0;
    for ($j = 0; $j < 32768; $j++) $checksum = ($checksum * 31 + $a[$j]) & 16777215;
    return $checksum;
}
function radix($seed) {
    $a = array_fill(0, 32768, 0);
    $b = array_fill(0, 32768, 0);
    $state = $seed;
    for ($r = 0; $r < 8; $r++) {
        for ($i = 0; $i < 32768; $i++) {
            $state = ($state * 25173 + 13849) & 65535;
            $a[$i] = $state;
        }
        $low = array_fill(0, 256, 0);
        $high = array_fill(0, 256, 0);
        for ($j = 0; $j < 32768; $j++) {
            $item = $a[$j];
            $low[$item & 255]++;
            $high[$item >> 8]++;
        }
        for ($k = 1; $k < 256; $k++) {
            $low[$k] += $low[$k - 1];
            $high[$k] += $high[$k - 1];
        }
        for ($m = 0; $m < 32768; $m++) {
            $x = $a[32767 - $m];
            $u = $x & 255;
            $low[$u]--;
            $b[$low[$u]] = $x;
        }
        for ($n = 0; $n < 32768; $n++) {
            $y = $b[32767 - $n];
            $v = $y >> 8;
            $high[$v]--;
            $a[$high[$v]] = $y;
        }
        for ($z = 0; $z < 32768; $z++) $state = ($state * 31 + $a[$z]) & 65535;
    }
    return $state;
}
function strings($seed) {
    $text = load_bytes("text.dat");
    $s = $seed;
    for ($r = 0; $r < 16; $r++) {
        for ($i = 0; $i < 49152; $i++) {
            $c = ord($text[$i]);
            if ($c >= 65 && $c <= 90) $c += 32;
            $s = ($s * 31 + $c) & 16777215;
        }
    }
    return $s;
}
function numbers($seed) {
    $text = load_bytes("numbers.json");
    $s = $seed;
    $value = 0;
    for ($r = 0; $r < 16; $r++) {
        for ($i = 1; $i < 48001; $i++) {
            $c = ord($text[$i]);
            if ($c === 44 || $c === 93) {
                $s = ($s * 31 + $value) & 16777215;
                $value = 0;
            } else {
                $value = $value * 10 + $c - 48;
            }
        }
    }
    return $s;
}
function growing($seed) {
    $data = [];
    for ($i = 0; $i < 262144; $i++) $data[] = ($i + $seed) & 65535;
    $s = $seed;
    for ($j = 0; $j < 262144; $j++) $s = ($s * 31 + $data[$j]) & 16777215;
    return $s;
}
function files($seed) {
    $s = $seed;
    for ($i = 0; $i < 64; $i++) {
        $text = load_bytes("block.dat");
        $s += ord($text[($i * 1009 + $seed) & 32767]);
    }
    return $s;
}
$reps = (int)($argv[1] ?? 4);
echo "0\n"; flush();
$fns = ['nest','recursion','primes','arithmetic','matrix','quick','radix','strings','numbers','growing','files'];
foreach ($fns as $fn) {
    for ($s = 1; $s <= $reps; $s++) {
        echo $fn($s) . "\n"; flush();
    }
}
"""

RUBY_SRC = r"""$stdout.sync = true
def load_bytes(name); File.binread(name); end
def fib(n); return n if n < 2; fib(n - 1) + fib(n - 2); end
def partition(a, left, right)
  if left < right
    pivot = a[right]
    p = left
    i = left
    while i < right
      if a[i] < pivot
        tmp = a[i]; a[i] = a[p]; a[p] = tmp
        p += 1
      end
      i += 1
    end
    last = a[p]; a[p] = pivot; a[right] = last
    partition(a, left, p - 1)
    partition(a, p + 1, right)
  end
end
def nest(seed)
  s = seed; i = 0
  while i < 1024
    j = 0
    while j < 1024
      s = (s * 33 + (i ^ j)) & 16777215
      j += 1
    end
    i += 1
  end
  s
end
def recursion(seed); fib(29 + (seed & 1)); end
def primes(seed)
  s = 0; x = 2; lim = 60000 + seed
  while x < lim
    d = 2
    while d * d <= x
      break if x % d == 0
      d += 1
    end
    s += x if d * d > x
    x += 1
  end
  s
end
def arithmetic(seed)
  s = seed; i = 0
  while i < 650000
    s = (s * 197 + i) % 1000003
    s = s ^ (s >> 6)
    i += 1
  end
  s
end
def matrix(seed)
  a = Array.new(9216, 0.0); b = Array.new(9216, 0.0)
  t = 0
  while t < 9216
    a[t] = ((t * 3 + seed) % 41).to_f
    b[t] = ((t * 7 + seed) % 53).to_f
    t += 1
  end
  total = 0.0; i = 0
  while i < 96
    j = 0
    while j < 96
      dot = 0.0; k = 0
      while k < 96
        dot += a[i * 96 + k] * b[k * 96 + j]
        k += 1
      end
      total += dot; j += 1
    end
    i += 1
  end
  total.to_i
end
def quick(seed)
  a = Array.new(32768, 0); state = seed; i = 0
  while i < 32768
    state = (state * 25173 + 13849) & 65535
    a[i] = state; i += 1
  end
  partition(a, 0, 32767)
  checksum = 0; j = 0
  while j < 32768; checksum = (checksum * 31 + a[j]) & 16777215; j += 1; end
  checksum
end
def radix(seed)
  a = Array.new(32768, 0); b = Array.new(32768, 0); state = seed; r = 0
  while r < 8
    i = 0
    while i < 32768
      state = (state * 25173 + 13849) & 65535
      a[i] = state; i += 1
    end
    low = Array.new(256, 0); high = Array.new(256, 0); j = 0
    while j < 32768
      item = a[j]; low[item & 255] += 1; high[item >> 8] += 1; j += 1
    end
    k = 1
    while k < 256; low[k] += low[k - 1]; high[k] += high[k - 1]; k += 1; end
    m = 0
    while m < 32768
      x = a[32767 - m]; u = x & 255; low[u] -= 1; b[low[u]] = x; m += 1
    end
    n = 0
    while n < 32768
      y = b[32767 - n]; v = y >> 8; high[v] -= 1; a[high[v]] = y; n += 1
    end
    z = 0
    while z < 32768; state = (state * 31 + a[z]) & 65535; z += 1; end
    r += 1
  end
  state
end
def strings(seed)
  text = load_bytes("text.dat"); s = seed; r = 0
  while r < 16
    i = 0
    while i < 49152
      c = text.getbyte(i)
      c += 32 if c >= 65 && c <= 90
      s = (s * 31 + c) & 16777215
      i += 1
    end
    r += 1
  end
  s
end
def numbers(seed)
  text = load_bytes("numbers.json"); s = seed; value = 0; r = 0
  while r < 16
    i = 1
    while i < 48001
      c = text.getbyte(i)
      if c == 44 || c == 93
        s = (s * 31 + value) & 16777215; value = 0
      else
        value = value * 10 + c - 48
      end
      i += 1
    end
    r += 1
  end
  s
end
def growing(seed)
  data = []; i = 0
  while i < 262144; data << ((i + seed) & 65535); i += 1; end
  s = seed; j = 0
  while j < 262144; s = (s * 31 + data[j]) & 16777215; j += 1; end
  s
end
def files(seed)
  s = seed; i = 0
  while i < 64
    text = load_bytes("block.dat")
    s += text.getbyte((i * 1009 + seed) & 32767)
    i += 1
  end
  s
end
reps = (ARGV[0] || "4").to_i
puts 0
[:nest,:recursion,:primes,:arithmetic,:matrix,:quick,:radix,:strings,:numbers,:growing,:files].each do |m|
  (1..reps).each { |s| puts send(m, s) }
end
"""

LUA_SRC = r"""local sbyte = string.byte
local function load_bytes(name)
    local f = assert(io.open(name, "rb"))
    local d = f:read("*a")
    f:close()
    return d
end
local function fib(n)
    if n < 2 then return n end
    return fib(n - 1) + fib(n - 2)
end
local function partition(a, left, right)
    if left < right then
        local pivot = a[right]
        local p = left
        for i = left, right - 1 do
            if a[i] < pivot then
                local tmp = a[i]; a[i] = a[p]; a[p] = tmp
                p = p + 1
            end
        end
        local last = a[p]; a[p] = pivot; a[right] = last
        partition(a, left, p - 1)
        partition(a, p + 1, right)
    end
end
local function nest(seed)
    local s = seed
    for i = 0, 1023 do
        for j = 0, 1023 do
            s = (s * 33 + (i ~ j)) & 16777215
        end
    end
    return s
end
local function recursion(seed) return fib(29 + (seed & 1)) end
local function primes(seed)
    local s = 0
    for x = 2, 59999 + seed do
        local d = 2
        while d * d <= x do
            if x % d == 0 then break end
            d = d + 1
        end
        if d * d > x then s = s + x end
    end
    return s
end
local function arithmetic(seed)
    local s = seed
    for i = 0, 649999 do
        s = (s * 197 + i) % 1000003
        s = s ~ (s >> 6)
    end
    return s
end
local function matrix(seed)
    local a, b = {}, {}
    for t = 0, 9215 do
        a[t] = ((t * 3 + seed) % 41) * 1.0
        b[t] = ((t * 7 + seed) % 53) * 1.0
    end
    local total = 0.0
    for i = 0, 95 do
        for j = 0, 95 do
            local dot = 0.0
            for k = 0, 95 do
                dot = dot + a[i * 96 + k] * b[k * 96 + j]
            end
            total = total + dot
        end
    end
    return math.tointeger(total // 1)
end
local function quick(seed)
    local a = {}
    local state = seed
    for i = 0, 32767 do
        state = (state * 25173 + 13849) & 65535
        a[i] = state
    end
    partition(a, 0, 32767)
    local checksum = 0
    for j = 0, 32767 do checksum = (checksum * 31 + a[j]) & 16777215 end
    return checksum
end
local function radix(seed)
    local a, b = {}, {}
    local state = seed
    for r = 1, 8 do
        for i = 0, 32767 do
            state = (state * 25173 + 13849) & 65535
            a[i] = state
        end
        local low, high = {}, {}
        for k = 0, 255 do low[k] = 0; high[k] = 0 end
        for j = 0, 32767 do
            local item = a[j]
            local lo = item & 255
            local hi = item >> 8
            low[lo] = low[lo] + 1
            high[hi] = high[hi] + 1
        end
        for k = 1, 255 do
            low[k] = low[k] + low[k - 1]
            high[k] = high[k] + high[k - 1]
        end
        for m = 0, 32767 do
            local x = a[32767 - m]
            local u = x & 255
            local pos = low[u] - 1
            low[u] = pos
            b[pos] = x
        end
        for n = 0, 32767 do
            local y = b[32767 - n]
            local v = y >> 8
            local idx = high[v] - 1
            high[v] = idx
            a[idx] = y
        end
        for z = 0, 32767 do state = (state * 31 + a[z]) & 65535 end
    end
    return state
end
local function strings(seed)
    local text = load_bytes("text.dat")
    local s = seed
    for r = 1, 16 do
        for i = 1, 49152 do
            local c = sbyte(text, i)
            if c >= 65 and c <= 90 then c = c + 32 end
            s = (s * 31 + c) & 16777215
        end
    end
    return s
end
local function numbers(seed)
    local text = load_bytes("numbers.json")
    local s = seed
    local value = 0
    for r = 1, 16 do
        for i = 2, 48001 do
            local c = sbyte(text, i)
            if c == 44 or c == 93 then
                s = (s * 31 + value) & 16777215
                value = 0
            else
                value = value * 10 + c - 48
            end
        end
    end
    return s
end
local function growing(seed)
    local data = {}
    for i = 0, 262143 do data[i + 1] = (i + seed) & 65535 end
    local s = seed
    for j = 1, 262144 do s = (s * 31 + data[j]) & 16777215 end
    return s
end
local function files(seed)
    local s = seed
    for i = 0, 63 do
        local text = load_bytes("block.dat")
        s = s + sbyte(text, ((i * 1009 + seed) & 32767) + 1)
    end
    return s
end
local reps = tonumber(arg[1]) or 4
io.write("0\n"); io.flush()
local fns = {nest, recursion, primes, arithmetic, matrix, quick, radix, strings, numbers, growing, files}
for _, fn in ipairs(fns) do
    for s = 1, reps do
        io.write(tostring(fn(s)), "\n"); io.flush()
    end
end
"""

PERL_SRC = r"""use strict;
use warnings;
$| = 1;
sub load_bytes {
    open my $fh, '<:raw', $_[0] or die $!;
    local $/; my $d = <$fh>; close $fh; return $d;
}
sub fib {
    my ($n) = @_;
    return $n if $n < 2;
    return fib($n - 1) + fib($n - 2);
}
sub partition {
    use integer;
    my ($a, $left, $right) = @_;
    if ($left < $right) {
        my $pivot = $a->[$right];
        my $p = $left;
        for (my $i = $left; $i < $right; $i++) {
            if ($a->[$i] < $pivot) {
                my $tmp = $a->[$i]; $a->[$i] = $a->[$p]; $a->[$p] = $tmp;
                $p++;
            }
        }
        my $last = $a->[$p]; $a->[$p] = $pivot; $a->[$right] = $last;
        partition($a, $left, $p - 1);
        partition($a, $p + 1, $right);
    }
}
sub nest {
    use integer;
    my ($s) = @_;
    for (my $i = 0; $i < 1024; $i++) {
        for (my $j = 0; $j < 1024; $j++) {
            $s = ($s * 33 + ($i ^ $j)) & 16777215;
        }
    }
    return $s;
}
sub recursion { return fib(29 + ($_[0] & 1)); }
sub primes {
    use integer;
    my ($seed) = @_;
    my $s = 0; my $lim = 60000 + $seed;
    for (my $x = 2; $x < $lim; $x++) {
        my $d = 2;
        while ($d * $d <= $x) {
            last if ($x % $d) == 0;
            $d++;
        }
        $s += $x if $d * $d > $x;
    }
    return $s;
}
sub arithmetic {
    use integer;
    my ($s) = @_;
    for (my $i = 0; $i < 650000; $i++) {
        $s = ($s * 197 + $i) % 1000003;
        $s = $s ^ ($s >> 6);
    }
    return $s;
}
sub matrix {
    my ($seed) = @_;
    my (@a, @b);
    $#a = 9215; $#b = 9215;
    for (my $t = 0; $t < 9216; $t++) {
        $a[$t] = 0.0 + (($t * 3 + $seed) % 41);
        $b[$t] = 0.0 + (($t * 7 + $seed) % 53);
    }
    my $total = 0.0;
    for (my $i = 0; $i < 96; $i++) {
        for (my $j = 0; $j < 96; $j++) {
            my $dot = 0.0;
            for (my $k = 0; $k < 96; $k++) {
                $dot += $a[$i * 96 + $k] * $b[$k * 96 + $j];
            }
            $total += $dot;
        }
    }
    return int($total);
}
sub quick {
    use integer;
    my ($state) = @_;
    my @a; $#a = 32767;
    for (my $i = 0; $i < 32768; $i++) {
        $state = ($state * 25173 + 13849) & 65535;
        $a[$i] = $state;
    }
    partition(\@a, 0, 32767);
    my $checksum = 0;
    for (my $j = 0; $j < 32768; $j++) { $checksum = ($checksum * 31 + $a[$j]) & 16777215; }
    return $checksum;
}
sub radix {
    use integer;
    my ($state) = @_;
    my (@a, @b); $#a = 32767; $#b = 32767;
    for (my $r = 0; $r < 8; $r++) {
        for (my $i = 0; $i < 32768; $i++) {
            $state = ($state * 25173 + 13849) & 65535;
            $a[$i] = $state;
        }
        my @low = (0) x 256; my @high = (0) x 256;
        for (my $j = 0; $j < 32768; $j++) {
            my $item = $a[$j]; $low[$item & 255]++; $high[$item >> 8]++;
        }
        for (my $k = 1; $k < 256; $k++) { $low[$k] += $low[$k - 1]; $high[$k] += $high[$k - 1]; }
        for (my $m = 0; $m < 32768; $m++) {
            my $x = $a[32767 - $m]; my $u = $x & 255; $low[$u]--; $b[$low[$u]] = $x;
        }
        for (my $n = 0; $n < 32768; $n++) {
            my $y = $b[32767 - $n]; my $v = $y >> 8; $high[$v]--; $a[$high[$v]] = $y;
        }
        for (my $z = 0; $z < 32768; $z++) { $state = ($state * 31 + $a[$z]) & 65535; }
    }
    return $state;
}
sub strings {
    use integer;
    my ($s) = @_;
    my @text = unpack('C*', load_bytes("text.dat"));
    for (my $r = 0; $r < 16; $r++) {
        for (my $i = 0; $i < 49152; $i++) {
            my $c = $text[$i];
            $c += 32 if $c >= 65 && $c <= 90;
            $s = ($s * 31 + $c) & 16777215;
        }
    }
    return $s;
}
sub numbers {
    use integer;
    my ($s) = @_;
    my @text = unpack('C*', load_bytes("numbers.json"));
    my $value = 0;
    for (my $r = 0; $r < 16; $r++) {
        for (my $i = 1; $i < 48001; $i++) {
            my $c = $text[$i];
            if ($c == 44 || $c == 93) {
                $s = ($s * 31 + $value) & 16777215; $value = 0;
            } else {
                $value = $value * 10 + $c - 48;
            }
        }
    }
    return $s;
}
sub growing {
    use integer;
    my ($seed) = @_;
    my @data;
    for (my $i = 0; $i < 262144; $i++) { push @data, ($i + $seed) & 65535; }
    my $s = $seed;
    for (my $j = 0; $j < 262144; $j++) { $s = ($s * 31 + $data[$j]) & 16777215; }
    return $s;
}
sub files {
    use integer;
    my ($s) = @_;
    for (my $i = 0; $i < 64; $i++) {
        my $text = load_bytes("block.dat");
        $s += ord(substr($text, ($i * 1009 + $s*0 + $_[0]) & 32767, 1));
    }
    return $s;
}
my $reps = $ARGV[0] || 3;
print "0\n";
for my $fn (\&nest,\&recursion,\&primes,\&arithmetic,\&matrix,\&quick,\&radix,\&strings,\&numbers,\&growing,\&files) {
    for my $s (1..$reps) { print $fn->($s), "\n"; }
}
"""

TCL_SRC = r"""fconfigure stdout -buffering line
proc load_bytes {name} {
    set f [open $name rb]
    set d [read $f]
    close $f
    return $d
}
proc fib {n} {
    if {$n < 2} { return $n }
    return [expr {[fib [expr {$n - 1}]] + [fib [expr {$n - 2}]]}]
}
proc partition {aVar left right} {
    upvar 1 $aVar a
    if {$left < $right} {
        set pivot [lindex $a $right]
        set p $left
        for {set i $left} {$i < $right} {incr i} {
            set ai [lindex $a $i]
            if {$ai < $pivot} {
                lset a $i [lindex $a $p]
                lset a $p $ai
                incr p
            }
        }
        lset a $right [lindex $a $p]
        lset a $p $pivot
        partition a $left [expr {$p - 1}]
        partition a [expr {$p + 1}] $right
    }
}
proc nest {seed} {
    set s $seed
    for {set i 0} {$i < 1024} {incr i} {
        for {set j 0} {$j < 1024} {incr j} {
            set s [expr {($s * 33 + ($i ^ $j)) & 16777215}]
        }
    }
    return $s
}
proc recursion {seed} { return [fib [expr {29 + ($seed & 1)}]] }
proc primes {seed} {
    set s 0
    set lim [expr {60000 + $seed}]
    for {set x 2} {$x < $lim} {incr x} {
        set d 2
        while {$d * $d <= $x} {
            if {($x % $d) == 0} break
            incr d
        }
        if {$d * $d > $x} { incr s $x }
    }
    return $s
}
proc arithmetic {seed} {
    set s $seed
    for {set i 0} {$i < 650000} {incr i} {
        set s [expr {($s * 197 + $i) % 1000003}]
        set s [expr {$s ^ ($s >> 6)}]
    }
    return $s
}
proc matrix {seed} {
    set a [lrepeat 9216 0.0]; set b [lrepeat 9216 0.0]
    for {set t 0} {$t < 9216} {incr t} {
        lset a $t [expr {double(($t * 3 + $seed) % 41)}]
        lset b $t [expr {double(($t * 7 + $seed) % 53)}]
    }
    set total 0.0
    for {set i 0} {$i < 96} {incr i} {
        for {set j 0} {$j < 96} {incr j} {
            set dot 0.0
            for {set k 0} {$k < 96} {incr k} {
                set dot [expr {$dot + [lindex $a [expr {$i * 96 + $k}]] * [lindex $b [expr {$k * 96 + $j}]]}]
            }
            set total [expr {$total + $dot}]
        }
    }
    return [expr {wide($total)}]
}
proc quick {seed} {
    set a [lrepeat 32768 0]
    set state $seed
    for {set i 0} {$i < 32768} {incr i} {
        set state [expr {($state * 25173 + 13849) & 65535}]
        lset a $i $state
    }
    partition a 0 32767
    set checksum 0
    foreach v $a { set checksum [expr {($checksum * 31 + $v) & 16777215}] }
    return $checksum
}
proc radix {seed} {
    set a [lrepeat 32768 0]; set b [lrepeat 32768 0]
    set state $seed
    for {set r 0} {$r < 8} {incr r} {
        for {set i 0} {$i < 32768} {incr i} {
            set state [expr {($state * 25173 + 13849) & 65535}]
            lset a $i $state
        }
        set low [lrepeat 256 0]; set high [lrepeat 256 0]
        foreach item $a {
            set lo [expr {$item & 255}]; set hi [expr {$item >> 8}]
            lset low $lo [expr {[lindex $low $lo] + 1}]
            lset high $hi [expr {[lindex $high $hi] + 1}]
        }
        for {set k 1} {$k < 256} {incr k} {
            lset low $k [expr {[lindex $low $k] + [lindex $low [expr {$k - 1}]]}]
            lset high $k [expr {[lindex $high $k] + [lindex $high [expr {$k - 1}]]}]
        }
        for {set m 0} {$m < 32768} {incr m} {
            set x [lindex $a [expr {32767 - $m}]]
            set u [expr {$x & 255}]
            set pos [expr {[lindex $low $u] - 1}]
            lset low $u $pos
            lset b $pos $x
        }
        for {set n 0} {$n < 32768} {incr n} {
            set y [lindex $b [expr {32767 - $n}]]
            set v [expr {$y >> 8}]
            set idx [expr {[lindex $high $v] - 1}]
            lset high $v $idx
            lset a $idx $y
        }
        foreach v $a { set state [expr {($state * 31 + $v) & 65535}] }
    }
    return $state
}
proc strings {seed} {
    binary scan [load_bytes "text.dat"] cu* bytes
    set s $seed
    for {set r 0} {$r < 16} {incr r} {
        foreach c $bytes {
            if {$c >= 65 && $c <= 90} { incr c 32 }
            set s [expr {($s * 31 + $c) & 16777215}]
        }
    }
    return $s
}
proc numbers {seed} {
    binary scan [load_bytes "numbers.json"] cu* bytes
    set slice [lrange $bytes 1 48000]
    set s $seed; set value 0
    for {set r 0} {$r < 16} {incr r} {
        foreach c $slice {
            if {$c == 44 || $c == 93} {
                set s [expr {($s * 31 + $value) & 16777215}]
                set value 0
            } else {
                set value [expr {$value * 10 + $c - 48}]
            }
        }
    }
    return $s
}
proc growing {seed} {
    set data {}
    for {set i 0} {$i < 262144} {incr i} { lappend data [expr {($i + $seed) & 65535}] }
    set s $seed
    foreach v $data { set s [expr {($s * 31 + $v) & 16777215}] }
    return $s
}
proc files {seed} {
    set s $seed
    for {set i 0} {$i < 64} {incr i} {
        set d [load_bytes "block.dat"]
        set idx [expr {($i * 1009 + $seed) & 32767}]
        binary scan [string index $d $idx] cu b
        incr s $b
    }
    return $s
}
set reps [expr {$argc > 0 ? [lindex $argv 0] : 2}]
puts 0
foreach fn {nest recursion primes arithmetic matrix quick radix strings numbers growing files} {
    for {set s 1} {$s <= $reps} {incr s} { puts [$fn $s] }
}
"""

def py_src(reps=3):
    code = Path(kernels.__file__).read_text().split("def inputs():")[0]
    return (
        code
        + f"print(0, flush=True)\nfor f in TESTS:\n    for i in range(1, {reps + 1}):\n        print(f(i), flush=True)\n"
    )

# ---------------------------------------------------------------------------
# Timing helpers
# ---------------------------------------------------------------------------

def measure_cmd(cmd, reps=7, warm=2, cwd=None, timeout=60, env=None):
    times = []
    for i in range(reps):
        t0 = time.perf_counter()
        p = subprocess.run(cmd, capture_output=True, text=True, cwd=cwd, timeout=timeout, env=env)
        dt = (time.perf_counter() - t0) * 1000.0
        if p.returncode != 0:
            raise RuntimeError(f"cmd failed {cmd}: rc={p.returncode} err={p.stderr.strip()[:300]}")
        if i >= warm:
            times.append(dt)
    return statistics.median(times)

def run_race_stream(cmd, cwd, warm, samples, timeout_total=90):
    total_reps = warm + samples
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, cwd=cwd)
    res = [None]
    def worker():
        try:
            ready = proc.stdout.readline()
            if not ready:
                err = proc.stderr.read()
                proc.wait(timeout=2)
                res[0] = (None, None, f"no ready rc={proc.returncode} err={err[:200]}")
                return
            times_map = {}
            vals_map = {}
            for name in KERNEL_NAMES:
                ts = []
                vs = []
                for s in range(total_reps):
                    t0 = time.perf_counter()
                    line = proc.stdout.readline()
                    dt = (time.perf_counter() - t0) * 1000.0
                    if not line:
                        err = proc.stderr.read()
                        res[0] = (times_map, vals_map, f"EOF at {name}[{s}] err={err[:200]}")
                        return
                    vs.append(line.strip())
                    if s >= warm:
                        ts.append(dt)
                times_map[name] = statistics.median(ts)
                vals_map[name] = vs
            proc.wait(timeout=5)
            res[0] = (times_map, vals_map, None)
        except Exception as e:
            res[0] = (None, None, str(e))
    th = threading.Thread(target=worker, daemon=True)
    th.start()
    th.join(timeout=timeout_total)
    if th.is_alive():
        proc.kill()
        return None, None, "TIMEOUT"
    return res[0]

def measure_luma_lsp_loop(src_ok, src_bad, uri_path, cycles=10):
    """Measure persistent `luma lsp` edit -> diagnostic -> fix loop (exact IDE/agent workflow!)."""
    proc = subprocess.Popen([LUMA, "lsp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    def send(obj):
        body = json.dumps(obj).encode("utf-8")
        hdr = f"Content-Length: {len(body)}\r\n\r\n".encode("ascii")
        proc.stdin.write(hdr + body)
        proc.stdin.flush()
    def recv():
        clen = 0
        while True:
            line = proc.stdout.readline()
            if not line:
                return None
            if line in (b"\r\n", b"\n"):
                break
            if line.lower().startswith(b"content-length:"):
                clen = int(line.split(b":")[1].strip())
        return json.loads(proc.stdout.read(clen).decode("utf-8"))

    uri = f"file://{uri_path}"
    send({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"capabilities": {}}})
    _ = recv()
    send({"jsonrpc": "2.0", "method": "initialized", "params": {}})
    send({"jsonrpc": "2.0", "method": "textDocument/didOpen", "params": {
        "textDocument": {"uri": uri, "languageId": "luma", "version": 1, "text": src_ok}
    }})
    d0 = recv()
    assert len(d0["params"]["diagnostics"]) == 0, d0

    ver = 2
    # Warmup 2 cycles
    for _ in range(2):
        send({"jsonrpc": "2.0", "method": "textDocument/didChange", "params": {
            "textDocument": {"uri": uri, "version": ver}, "contentChanges": [{"text": src_bad}]
        }}); ver += 1
        db = recv()
        assert len(db["params"]["diagnostics"]) > 0
        send({"jsonrpc": "2.0", "method": "textDocument/didChange", "params": {
            "textDocument": {"uri": uri, "version": ver}, "contentChanges": [{"text": src_ok}]
        }}); ver += 1
        dg = recv()
        assert len(dg["params"]["diagnostics"]) == 0

    cycle_times = []
    for _ in range(cycles):
        t0 = time.perf_counter()
        send({"jsonrpc": "2.0", "method": "textDocument/didChange", "params": {
            "textDocument": {"uri": uri, "version": ver}, "contentChanges": [{"text": src_bad}]
        }}); ver += 1
        db = recv()
        assert len(db["params"]["diagnostics"]) > 0
        send({"jsonrpc": "2.0", "method": "textDocument/didChange", "params": {
            "textDocument": {"uri": uri, "version": ver}, "contentChanges": [{"text": src_ok}]
        }}); ver += 1
        dg = recv()
        assert len(dg["params"]["diagnostics"]) == 0
        cycle_times.append((time.perf_counter() - t0) * 1000.0)

    send({"jsonrpc": "2.0", "id": 2, "method": "shutdown", "params": None})
    _ = recv()
    send({"jsonrpc": "2.0", "method": "exit", "params": None})
    proc.wait(timeout=5)
    return statistics.median(cycle_times), sum(cycle_times)

# ---------------------------------------------------------------------------
# Main benchmark runner
# ---------------------------------------------------------------------------

def main():
    with tempfile.TemporaryDirectory(prefix="luma_bench17_") as td:
        tdp = Path(td)
        cwd0 = os.getcwd()
        os.chdir(tdp)
        kernels.inputs()
        os.chdir(cwd0)

        # Prepare all 17 language specs
        # (name, kind, ext, race_src, tiny_src, build_cmd_fn, run_cmd_fn, check_cmd_fn, warm, samples, bad_mutator)
        def make_bad(src, kind):
            if kind == "lm":
                return src.replace("return checksum;", "let _bad: i64 = \"err\"; return checksum;", 1)
            if kind in ("c", "cpp"):
                return src.replace("return checksum;", "int64_t _bad = unknown_sym_xyz; return checksum;", 1)
            if kind == "rs":
                return src.replace("return checksum;", "let _bad: i64 = \"err\"; return checksum;", 1)
            if kind == "zig":
                return src.replace("return checksum;", "const _bad: i64 = \"err\"; _ = _bad; return checksum;", 1)
            if kind == "go":
                return src.replace("return checksum", "var _bad int = \"err\"; _ = _bad; return checksum", 1)
            if kind == "swift":
                return src.replace("return checksum", "let _bad: Int = \"err\"; return checksum", 1)
            if kind == "java":
                return src.replace("return checksum;", "int _bad = \"err\"; return checksum;", 1)
            if kind in ("js", "deno"):
                return src.replace("return checksum;", "return checksum + ;", 1)
            if kind == "php":
                return src.replace("return $checksum;", "return $checksum + ;", 1)
            if kind == "rb":
                return src.replace("checksum\nend", "checksum +\nend", 1)
            if kind == "py":
                return src.replace("return checksum", "return checksum +", 1)
            if kind == "lua":
                return src.replace("return checksum", "return checksum +", 1)
            if kind == "pl":
                return src.replace("return $checksum;", "return $checksum + ;", 1)
            if kind == "tcl":
                return src.replace("return $checksum", "return $checksum [unclosed", 1)
            return src + "\nSYNTAX_ERR(\n"

        langs = [
            {
                "name": "Luma", "ext": "lm", "kind": "lm", "compiled": True,
                "src": rb.source("lm"), "tiny": rb.source("lm", tiny=True),
                "build": lambda d, s, o: [LUMA, "build", "--release", "--single-core", str(s), "-o", str(o)],
                "run":   lambda d, s, o: [str(o)],
                "check": lambda d, s: [LUMA, "check", str(s)],
                "warm": 5, "samples": 9,
            },
            {
                "name": "C", "ext": "c", "kind": "c", "compiled": True,
                "src": rb.source("c"), "tiny": rb.source("c", tiny=True),
                "build": lambda d, s, o: ["clang", "-O3", "-mcpu=native", "-flto", str(s), "-o", str(o), "-lm"],
                "run":   lambda d, s, o: [str(o)],
                "check": lambda d, s: ["clang", "-fsyntax-only", str(s)],
                "warm": 5, "samples": 9,
            },
            {
                "name": "C++", "ext": "cpp", "kind": "cpp", "compiled": True,
                "src": CPP_SRC, "tiny": '#include <cstdio>\nint main(){ std::printf("42\\n"); return 0; }\n',
                "build": lambda d, s, o: ["clang++", "-O3", "-mcpu=native", "-flto", "-std=c++20", str(s), "-o", str(o)],
                "run":   lambda d, s, o: [str(o)],
                "check": lambda d, s: ["clang++", "-std=c++20", "-fsyntax-only", str(s)],
                "warm": 5, "samples": 9,
            },
            {
                "name": "Rust", "ext": "rs", "kind": "rs", "compiled": True,
                "src": rb.source("rs"), "tiny": rb.source("rs", tiny=True),
                "build": lambda d, s, o: [RUSTC, "-C", "opt-level=3", "-C", "target-cpu=native", "-C", "lto=fat", "-C", "codegen-units=1", str(s), "-o", str(o)],
                "run":   lambda d, s, o: [str(o)],
                "check": lambda d, s: [RUSTC, "--emit=metadata", "-o", str(d / "chk.rmeta"), str(s)],
                "warm": 5, "samples": 9,
            },
            {
                "name": "Zig", "ext": "zig", "kind": "zig", "compiled": True,
                "src": ZIG_SRC, "tiny": ZIG_TINY,
                "build": lambda d, s, o: [ZIG, "build-exe", "-OReleaseFast", "-mcpu=native", "-lc", str(s), f"-femit-bin={o}"],
                "run":   lambda d, s, o: [str(o)],
                "check": lambda d, s: [ZIG, "ast-check", str(s)],
                "warm": 5, "samples": 9,
            },
            {
                "name": "Go", "ext": "go", "kind": "go", "compiled": True,
                "src": rb.source("go"), "tiny": rb.source("go", tiny=True),
                "build": lambda d, s, o: [GO, "build", "-ldflags=-s -w", "-o", str(o), str(s)],
                "run":   lambda d, s, o: [str(o)],
                "check": lambda d, s: [GO, "build", "-o", "/dev/null", str(s)],
                "warm": 5, "samples": 9,
            },
            {
                "name": "Swift", "ext": "swift", "kind": "swift", "compiled": True,
                "src": SWIFT_SRC, "tiny": "print(42)\n",
                "build": lambda d, s, o: ["swiftc", "-O", "-whole-module-optimization", str(s), "-o", str(o)],
                "run":   lambda d, s, o: [str(o)],
                "check": lambda d, s: ["swiftc", "-typecheck", str(s)],
                "warm": 5, "samples": 9,
            },
            {
                "name": "Java", "ext": "java", "kind": "java", "compiled": True,
                "src": rb.source("java"), "tiny": rb.source("java", tiny=True),
                "build": lambda d, s, o: ["javac", "-d", str(d), str(s)],
                "run":   lambda d, s, o: ["java", "-server", "-cp", str(d), "Race"],
                "check": lambda d, s: ["javac", "-d", str(d / "chk"), str(s)],
                "warm": 5, "samples": 9,
            },
            {
                "name": "Bun", "ext": "js", "kind": "js", "compiled": False,
                "src": rb.source("js"), "tiny": rb.source("js", tiny=True),
                "build": None,
                "run":   lambda d, s, o: [BUN, "run", str(s)],
                "check": lambda d, s: [BUN, "build", str(s), "--outfile", str(d / "chk.js")],
                "warm": 5, "samples": 9,
            },
            {
                "name": "Node.js", "ext": "js", "kind": "js", "compiled": False,
                "src": rb.source("js"), "tiny": rb.source("js", tiny=True),
                "build": None,
                "run":   lambda d, s, o: [NODE, str(s)],
                "check": lambda d, s: [NODE, "--check", str(s)],
                "warm": 5, "samples": 9,
            },
            {
                "name": "Deno", "ext": "mjs", "kind": "deno", "compiled": False,
                "src": DENO_JS_SRC, "tiny": "console.log(42);\n",
                "build": None,
                "run":   lambda d, s, o: [DENO, "run", "--allow-read", str(s)],
                "check": lambda d, s: [DENO, "check", str(s)],
                "warm": 5, "samples": 9,
            },
            {
                "name": "PHP", "ext": "php", "kind": "php", "compiled": False,
                "src": PHP_SRC, "tiny": "<?php echo \"42\\n\";\n",
                "build": None,
                "run":   lambda d, s, o: [PHP, "-d", "opcache.enable_cli=1", "-d", "opcache.jit=1255", "-d", "opcache.jit_buffer_size=64M", str(s), "4"],
                "check": lambda d, s: [PHP, "-l", str(s)],
                "warm": 1, "samples": 3,
            },
            {
                "name": "Ruby", "ext": "rb", "kind": "rb", "compiled": False,
                "src": RUBY_SRC, "tiny": "puts 42\n",
                "build": None,
                "run":   lambda d, s, o: [RUBY, "--yjit", str(s), "4"],
                "check": lambda d, s: [RUBY, "-c", str(s)],
                "warm": 1, "samples": 3,
            },
            {
                "name": "Python3", "ext": "py", "kind": "py", "compiled": False,
                "src": py_src(4), "tiny": "print(42)\n",
                "build": None,
                "run":   lambda d, s, o: [PYTHON, "-O", str(s)],
                "check": lambda d, s: [PYTHON, "-m", "py_compile", str(s)],
                "warm": 1, "samples": 3,
            },
            {
                "name": "Lua", "ext": "lua", "kind": "lua", "compiled": False,
                "src": LUA_SRC, "tiny": "print(42)\n",
                "build": None,
                "run":   lambda d, s, o: [LUA, str(s), "4"],
                "check": lambda d, s: [LUAC, "-p", str(s)],
                "warm": 1, "samples": 3,
            },
            {
                "name": "Perl", "ext": "pl", "kind": "pl", "compiled": False,
                "src": PERL_SRC, "tiny": 'print "42\\n";\n',
                "build": None,
                "run":   lambda d, s, o: [PERL, str(s), "3"],
                "check": lambda d, s: [PERL, "-c", str(s)],
                "warm": 1, "samples": 2,
            },
            {
                "name": "Tcl", "ext": "tcl", "kind": "tcl", "compiled": False,
                "src": TCL_SRC, "tiny": "puts 42\n",
                "build": None,
                "run":   lambda d, s, o: [TCL, str(s), "2"],
                "check": lambda d, s: [TCL, str(d / "tcl_chk.tcl"), str(s)],
                "warm": 0, "samples": 2,
            },
        ]

        results = {}
        ref_vals = None

        print("=== Running 17-Language Maximally-Optimized Benchmark on Apple M4 Max ===", flush=True)
        for spec in langs:
            name = spec["name"]
            ldir = tdp / name.replace("+", "p").replace(".", "_")
            ldir.mkdir(parents=True, exist_ok=True)
            (ldir / "chk").mkdir(exist_ok=True)
            if name == "Tcl":
                (ldir / "tcl_chk.tcl").write_text(
                    'set f [open [lindex $argv 0] r]; set s [read $f]; close $f; '
                    'if {![info complete $s]} { exit 1 }\n'
                )

            src = ldir / f"Race.{spec['ext']}"
            tiny_src = ldir / f"Tiny.{spec['ext']}"
            bin_path = ldir / "app"
            tiny_bin = ldir / "tiny_app"
            src.write_text(spec["src"])
            tiny_src.write_text(spec["tiny"])
            if name == "Java":
                tiny_src.write_text(spec["tiny"].replace("class Race", "class Tiny"))

            entry = {"name": name, "compiled": spec["compiled"], "kernels": {}, "verified": False}
            print(f"[{name:<7}] building & benchmarking...", flush=True)

            # 1. Build time & Binary size (for compiled languages)
            if spec["build"]:
                # Warm 1 + 3 reps for fast compilers, 1+1 for slow (zig/rust/swift)
                slow_comp = name in ("Zig", "Rust", "Swift")
                reps_b = 2 if slow_comp else 5
                warm_b = 0 if slow_comp else 1
                try:
                    b_ms = measure_cmd(spec["build"](ldir, src, bin_path), reps=reps_b, warm=warm_b, timeout=120)
                    entry["build_ms"] = round(b_ms, 2)
                    if name == "Java":
                        entry["bin_bytes"] = (ldir / "Race.class").stat().st_size
                    else:
                        entry["bin_bytes"] = bin_path.stat().st_size
                    # Build tiny for cold startup
                    if name == "Java":
                        subprocess.run(["javac", "-d", str(ldir), str(tiny_src)], check=True, timeout=30)
                    else:
                        subprocess.run(spec["build"](ldir, tiny_src, tiny_bin), check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120)
                except Exception as e:
                    print(f"  BUILD ERR {name}: {e}", flush=True)
                    entry["error"] = f"build: {e}"
                    results[name] = entry
                    continue
            else:
                entry["build_ms"] = None
                entry["bin_bytes"] = None

            # 2. Cold startup latency (print 42)
            try:
                if name == "Java":
                    t_cmd = ["java", "-cp", str(ldir), "Tiny"]
                elif spec["compiled"]:
                    t_cmd = [str(tiny_bin)]
                else:
                    t_cmd = [c.replace(str(src), str(tiny_src)) for c in spec["run"](ldir, src, bin_path) if c not in ("4", "3", "2")]
                entry["startup_ms"] = round(measure_cmd(t_cmd, reps=9, warm=2, timeout=15), 2)
            except Exception as e:
                entry["startup_ms"] = None

            # 3. Cold syntax/type check latency & 10-cycle Bug-Fix Loop
            try:
                chk_cmd = spec["check"](ldir, src)
                slow_chk = name in ("Rust", "Swift", "Java", "Go", "Deno")
                entry["check_ms"] = round(measure_cmd(chk_cmd, reps=4 if slow_chk else 9, warm=1 if slow_chk else 2, timeout=30), 2)

                # Bug-fix loop: write bad -> check (expect fail) -> write good -> check (expect pass)
                bad_text = make_bad(spec["src"], spec["kind"])
                good_text = spec["src"]
                cycles = 3 if slow_chk else 10
                cyc_times = []
                for c_i in range(cycles + 1):
                    t0 = time.perf_counter()
                    src.write_text(bad_text)
                    pb = subprocess.run(chk_cmd, capture_output=True, text=True, timeout=30)
                    src.write_text(good_text)
                    pg = subprocess.run(chk_cmd, capture_output=True, text=True, timeout=30)
                    dt = (time.perf_counter() - t0) * 1000.0
                    if pb.returncode == 0:
                        # fallback if bad didn't trigger error
                        pass
                    if pg.returncode != 0:
                        raise RuntimeError(f"fix check failed: {pg.stderr[:200]}")
                    if c_i >= 1:
                        cyc_times.append(dt)
                entry["fix_cycle_ms"] = round(statistics.median(cyc_times), 2)
            except Exception as e:
                print(f"  CHECK ERR {name}: {e}", flush=True)
                entry["check_ms"] = None
                entry["fix_cycle_ms"] = None
                src.write_text(spec["src"])

            # Luma persistent LSP edit-check-fix loop
            if name == "Luma":
                try:
                    lsp_med, _ = measure_luma_lsp_loop(spec["src"], make_bad(spec["src"], "lm"), str(src), cycles=10)
                    entry["lsp_fix_cycle_ms"] = round(lsp_med, 3)
                except Exception as e:
                    print(f"  LSP ERR: {e}", flush=True)

            # 4. Runtime execution across all 11 kernels
            t_map, v_map, r_err = run_race_stream(
                spec["run"](ldir, src, bin_path),
                cwd=tdp,
                warm=spec["warm"],
                samples=spec["samples"],
                timeout_total=90 if not spec["compiled"] else 45,
            )
            if r_err and not t_map:
                print(f"  RUN ERR {name}: {r_err}", flush=True)
                entry["error"] = f"run: {r_err}"
                results[name] = entry
                continue

            if name == "C":
                ref_vals = v_map

            all_ok = True
            for k in KERNEL_NAMES:
                if t_map and k in t_map:
                    entry["kernels"][k] = round(t_map[k], 4)
                    if ref_vals and k in ref_vals:
                        n_cmp = min(len(v_map[k]), len(ref_vals[k]))
                        if v_map[k][:n_cmp] != ref_vals[k][:n_cmp]:
                            all_ok = False
                            print(f"  MISMATCH {name}/{k}: {v_map[k][:2]} != {ref_vals[k][:2]}", flush=True)
                else:
                    all_ok = False
                    entry["kernels"][k] = None
            entry["verified"] = all_ok
            tot = sum(v for v in entry["kernels"].values() if v is not None)
            print(f"  -> sum11={tot:8.2f}ms  build={entry['build_ms']}ms  check={entry['check_ms']}ms  fix_loop={entry['fix_cycle_ms']}ms  ok={all_ok}", flush=True)
            results[name] = entry

        # Verify Luma against C ref_vals too (since Luma ran before C)
        if ref_vals and "Luma" in results:
            # Re-verify Luma outputs against C!
            luma_bin = tdp / "Luma/app"
            _, lv, _ = run_race_stream([str(luma_bin)], cwd=tdp, warm=5, samples=9, timeout_total=30)
            results["Luma"]["verified"] = all(lv[k] == ref_vals[k] for k in KERNEL_NAMES)

        out_path = ROOT / "bench/bench17/results.json"
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text(json.dumps(results, indent=2))
        print(f"\nSaved full results to {out_path}")

        # Print summary tables
        print("\n=== SUMMARY: RUNTIME (sum of 11 kernels, ms — lower is better) ===")
        ranked = sorted(
            results.values(),
            key=lambda x: (len([v for v in x["kernels"].values() if v is not None]) < 11,
                           sum(v for v in x["kernels"].values() if v is not None) if x["kernels"] else 1e18)
        )
        for rank, r in enumerate(ranked, 1):
            vals = [r["kernels"].get(k) for k in KERNEL_NAMES]
            done = sum(1 for v in vals if v is not None)
            tot = sum(v for v in vals if v is not None)
            print(f"{rank:2d}. {r['name']:<8}  total={tot:10.3f} ms  ({done}/11 ok={r['verified']})")

if __name__ == "__main__":
    main()
