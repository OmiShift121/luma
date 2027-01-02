import std/[os, strutils, monotimes, times, base64, sha1]
const N = 1048576
proc loop(): int = (var x = 42; for i in 0 ..< 20000000: (x = x * 16807 mod 2147483647; if x mod 2 == 0: result += x mod 7 else: result = result xor (x div 8)))
proc tak(x, y, z: int): int = (if y < x: tak(tak(x - 1, y, z), tak(y - 1, z, x), tak(z - 1, x, y)) else: z)
proc fib(n: int): int = (if n < 2: n else: fib(n - 1) + fib(n - 2))
let src = repeat("0123456789abcdef", N div 16)
var dst = newString(N)
proc mem(): int = (for i in 0 ..< 100: (copyMem(addr dst[0], unsafeAddr src[0], N); dst[N - 1 - i] = '\1'; result += dst.find('\1'); result += int(dst == src)))
proc churn(): int = (var v = newSeq[string](1024); for i in 0 ..< 1000000: (v[i mod 1024] = "key-" & $i; result += v[i * 7 mod 1024].len))
var lines = ""
for r in 1 .. parseInt(paramStr(2)):
  let t = getMonoTime()
  let o = case paramStr(1)
    of "loop": $loop()
    of "tak": $tak(parseInt("24"), 16, 8)
    of "fib": $fib(parseInt("32"))
    of "mem": $mem()
    of "churn": $churn()
    of "sha1": toLowerAscii($secureHash(src))
    else: (let s = encode(src); $(s.len + ord(s[s.len div 2])))
  lines.add o & " " & $(getMonoTime() - t).inNanoseconds & "\n"
stdout.write lines
