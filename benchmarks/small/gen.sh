#!/bin/sh
# Hello, empty and compute programs for every language, written to directory $1
d=$1; mkdir -p "$d"; cd "$d" || exit 1
w() { cat > "$1"; }
w hello.c <<'X'
#include <stdio.h>
int main(void) { puts("Hello"); }
X
w empty.c <<'X'
int main(void) { return 0; }
X
w compute.c <<'X'
#include <stdio.h>
#include <stdlib.h>
int main(int c, char **v) { long long x = atoll(v[1]), s = 0; for (int i = 0; i < 1000000; i++) { x = x * 16807 % 2147483647; if (x % 2 == 0) s += x % 7; else s ^= x / 8; } printf("%lld\n", s); }
X
w hello.cpp <<'X'
#include <iostream>
int main() { std::cout << "Hello\n"; }
X
w empty.cpp <<'X'
int main() {}
X
w compute.cpp <<'X'
#include <iostream>
#include <string>
int main(int, char **v) { long long x = std::stoll(v[1]), s = 0; for (int i = 0; i < 1000000; i++) { x = x * 16807 % 2147483647; if (x % 2 == 0) s += x % 7; else s ^= x / 8; } std::cout << s << "\n"; }
X
w hello.rs <<'X'
fn main() { println!("Hello"); }
X
w empty.rs <<'X'
fn main() {}
X
w compute.rs <<'X'
fn main() { let mut x: i64 = std::env::args().nth(1).unwrap().parse().unwrap(); let mut s = 0i64; for _ in 0..1000000 { x = x * 16807 % 2147483647; if x % 2 == 0 { s += x % 7 } else { s ^= x / 8 } } println!("{s}"); }
X
w hello.go <<'X'
package main
import "fmt"
func main() { fmt.Println("Hello") }
X
w empty.go <<'X'
package main
func main() {}
X
w compute.go <<'X'
package main
import ("fmt"; "os"; "strconv")
func main() { x, _ := strconv.ParseInt(os.Args[1], 10, 64); var s int64; for i := 0; i < 1000000; i++ { x = x * 16807 % 2147483647; if x%2 == 0 { s += x % 7 } else { s ^= x / 8 } }; fmt.Println(s) }
X
w hello.zig <<'X'
const std = @import("std");
pub fn main(init: std.process.Init) !void { try std.Io.File.stdout().writeStreamingAll(init.io, "Hello\n"); }
X
w empty.zig <<'X'
pub fn main() void {}
X
w compute.zig <<'X'
const std = @import("std");
pub fn main(init: std.process.Init) !void { const a = try init.minimal.args.toSlice(init.arena.allocator()); var x = try std.fmt.parseInt(i64, a[1], 10); var s: i64 = 0;
    for (0..1000000) |_| { x = @rem(x * 16807, 2147483647); if (@rem(x, 2) == 0) { s += @rem(x, 7); } else { s ^= @divTrunc(x, 8); } }
    var b: [32]u8 = undefined; try std.Io.File.stdout().writeStreamingAll(init.io, try std.fmt.bufPrint(&b, "{d}\n", .{s})); }
X
w hello.swift <<'X'
print("Hello")
X
w empty.swift <<'X'
X
w compute.swift <<'X'
var x = Int(CommandLine.arguments[1])!, s = 0
for _ in 0..<1000000 { x = x * 16807 % 2147483647; if x % 2 == 0 { s += x % 7 } else { s ^= x / 8 } }
print(s)
X
w hello.nim <<'X'
echo "Hello"
X
w empty.nim <<'X'
discard
X
w compute.nim <<'X'
import std/[os, strutils]
proc main() =
  var x = parseBiggestInt(paramStr(1)).int64
  var s = 0'i64
  for i in 0 ..< 1000000:
    x = x * 16807 mod 2147483647
    if x mod 2 == 0: s += x mod 7
    else: s = s xor (x div 8)
  echo s
main()
X
w hello.ml <<'X'
let () = print_endline "Hello"
X
w empty.ml <<'X'
let () = ()
X
w compute.ml <<'X'
let () = let x = ref (int_of_string Sys.argv.(1)) and s = ref 0 in
  for _ = 1 to 1000000 do x := !x * 16807 mod 2147483647; if !x mod 2 = 0 then s := !s + !x mod 7 else s := !s lxor (!x / 8) done; Printf.printf "%d\n" !s
X
w hello.blood <<'X'
namespace hello
pub fn main() needs { std.sys.Stdio } fails { std.sys.IoError } { std.sys.Stdio.write_out(b"Hello\n")? }
X
w empty.blood <<'X'
namespace empty
pub fn main() {}
X
w compute.blood <<'X'
namespace compute
pub fn main() needs { std.sys.Host } fails { std.sys.IoError, std.Malformed, std.Overflow } {
    let x: i64 = std.num.parse_i64(std.os.args()[0u64])?; let s: i64 = 0; let i: i64 = 0
    while i < 1000000 { x = x * 16807 % 2147483647; if x % 2 == 0 { s = s + x % 7 } else { s = s ^ (x / 8) }; i = i + 1 }
    std.sys.Stdio.write_out(std.bytes.of_str("$s\n"))?
}
X
w hello.lm <<'X'
function main() { println("Hello"); }
X
w empty.lm <<'X'
function main() {}
X
w compute.lm <<'X'
import * as os from "os";
function main() {
    let x: i64 = 0; const a = os.argStr(1); let s: i64 = 0;
    for (let i: i64 = 0; i < a.len() as i64; i += 1) { x = x * 10 + a[i] as i64 - 48; }
    for (let i: i64 = 0; i < 1000000; i += 1) { x = x * 16807 % 2147483647; if (x % 2 == 0) { s += x % 7; } else { s = s ^ (x / 8); } }
    println(s);
}
X
w Hello.java <<'X'
class Hello { public static void main(String[] a) { System.out.println("Hello"); } }
X
echo 'console.log("Hello")' > hello.mjs; echo 'print("Hello")' > hello.py; echo 'print("Hello")' > hello.lua; echo 'puts "Hello"' > hello.rb
echo '<?php echo "Hello\n";' > hello.php; echo 'print "Hello\n";' > hello.pl; echo 'puts "Hello"' > hello.tcl
echo 'echo Hello' > hello.sh; echo 'BEGIN { print "Hello" }' > hello.awk; echo '"Hello"' > hello.scpt.txt
