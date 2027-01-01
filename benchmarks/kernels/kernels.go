package main

import ("bytes"; "crypto/sha1"; "encoding/base64"; "fmt"; "os"; "strconv"; "time")

const N = 1048576
func loop() int64 { var x, s int64 = 42, 0; for i := 0; i < 20000000; i++ { x = x * 16807 % 2147483647; if x%2 == 0 { s += x % 7 } else { s ^= x / 8 } }; return s }
func tak(x, y, z int64) int64 { if y < x { return tak(tak(x-1, y, z), tak(y-1, z, x), tak(z-1, x, y)) }; return z }
func fib(n int64) int64 { if n < 2 { return n }; return fib(n-1) + fib(n-2) }
func mem(src, dst []byte) int64 { var t int64; for i := 0; i < 100; i++ { copy(dst, src); dst[N-1-i] = 1; t += int64(bytes.IndexByte(dst, 1)); if bytes.Equal(dst, src) { t++ } }; return t }
func churn() int64 { v := make([]string, 1024); var t int64; for i := 0; i < 1000000; i++ { v[i%1024] = "key-" + strconv.Itoa(i); t += int64(len(v[i*7%1024])) }; return t }
func main() {
	src := bytes.Repeat([]byte("0123456789abcdef"), N/16); dst := make([]byte, N); reps, _ := strconv.Atoi(os.Args[2]); var out bytes.Buffer
	for ; reps > 0; reps-- { t := time.Now(); var o string
		switch os.Args[1] { case "loop": o = fmt.Sprint(loop()); case "tak": o = fmt.Sprint(tak(24, 16, 8)); case "fib": o = fmt.Sprint(fib(32)); case "mem": o = fmt.Sprint(mem(src, dst)); case "churn": o = fmt.Sprint(churn()); case "sha1": o = fmt.Sprintf("%x", sha1.Sum(src))
		default: s := base64.StdEncoding.EncodeToString(src); o = fmt.Sprint(len(s) + int(s[len(s)/2])) }
		d := time.Since(t); fmt.Fprintln(&out, o, d.Nanoseconds()) }
	os.Stdout.Write(out.Bytes())
}
