import { createHash } from "node:crypto";
import { Buffer } from "node:buffer";
import process from "node:process";
const N = 1048576, src = Buffer.from("0123456789abcdef".repeat(N / 16)), dst = Buffer.alloc(N);
function loop() { let x = 42, s = 0; for (let i = 0; i < 20000000; i++) { x = x * 16807 % 2147483647; if (x % 2 === 0) s += x % 7; else s ^= x >> 3; } return s; }
function tak(x, y, z) { return y < x ? tak(tak(x - 1, y, z), tak(y - 1, z, x), tak(z - 1, x, y)) : z; }
function fib(n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }
function mem() { let t = 0; for (let i = 0; i < 100; i++) { src.copy(dst); dst[N - 1 - i] = 1; t += dst.indexOf(1); if (dst.equals(src)) t++; } return t; }
function churn() { const v = new Array(1024).fill(""); let t = 0; for (let i = 0; i < 1000000; i++) { v[i % 1024] = "key-" + i; t += v[i * 7 % 1024].length; } return t; }
const f = { loop, tak: () => tak(24, 16, 8), fib: () => fib(32), mem, churn, sha1: () => createHash("sha1").update(src).digest("hex"), b64: () => { const s = src.toString("base64"); return s.length + s.charCodeAt(s.length >> 1); } }[process.argv[2]];
let out = "";
for (let r = +process.argv[3]; r-- > 0;) { const t = process.hrtime.bigint(), x = f(), d = process.hrtime.bigint() - t; out += x + " " + d + "\n"; }
process.stdout.write(out);
