import CryptoKit
import Foundation
let N = 1048576
func loop() -> Int { var x = 42, s = 0; for _ in 0..<20000000 { x = x * 16807 % 2147483647; if x % 2 == 0 { s += x % 7 } else { s ^= x / 8 } }; return s }
func tak(_ x: Int, _ y: Int, _ z: Int) -> Int { y < x ? tak(tak(x - 1, y, z), tak(y - 1, z, x), tak(z - 1, x, y)) : z }
func fib(_ n: Int) -> Int { n < 2 ? n : fib(n - 1) + fib(n - 2) }
let src = [UInt8]((0..<N).map { Array("0123456789abcdef".utf8)[$0 % 16] })
func mem() -> Int { var t = 0; for i in 0..<100 { var dst = src; dst[N - 1 - i] = 1; t += dst.withUnsafeBytes { memchr($0.baseAddress!, 1, N)! - UnsafeMutableRawPointer(mutating: $0.baseAddress!) }; t += dst == src ? 1 : 0 }; return t }
func churn() -> Int { var v = [String](repeating: "", count: 1024), t = 0; for i in 0..<1000000 { v[i % 1024] = "key-" + String(i); t += v[i * 7 % 1024].utf8.count }; return t }
let a = CommandLine.arguments
for _ in 0..<Int(a[2])! { let t = DispatchTime.now().uptimeNanoseconds; var o: String
  switch a[1] { case "loop": o = "\(loop())"; case "tak": o = "\(tak(Int("24")!, 16, 8))"; case "fib": o = "\(fib(Int("32")!))"; case "mem": o = "\(mem())"; case "churn": o = "\(churn())"; case "sha1": o = Insecure.SHA1.hash(data: src).map { String(format: "%02x", $0) }.joined()
  default: let s = Data(src).base64EncodedData(); o = "\(s.count + Int(s[s.count / 2]))" }
  print(o, DispatchTime.now().uptimeNanoseconds - t) }
