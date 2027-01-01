package main

import ("bytes"; "crypto/sha1"; "encoding/base64"; "fmt"; "io"; "net"; "os"; "runtime/debug"; "strconv"; "strings"; "time")

func rss() int { b, _ := os.ReadFile("/proc/self/statm"); n, _ := strconv.Atoi(strings.Fields(string(b))[1]); return n * 4 }
func run(op string, a, b []byte, n int) int {
	loops, t := (1<<26)/(n+64), 0
	switch op {
	case "memcpy": for i := 0; i < loops; i++ { a[0] = byte(i); copy(b[:n], a[:n]); t += int(b[0]) }
	case "memmove": for i := 0; i < loops; i++ { a[0] = byte(i); copy(a[1:n+1], a[:n]); t += int(a[1]) }
	case "memcmp": copy(b, a[:n]); b[n-1] = 'y'; for i := 0; i < loops; i++ { if bytes.Compare(a[:n], b[:n]) < 0 { t++ } }
	case "strlen": for i := 0; i < loops; i++ { t += bytes.IndexByte(a, 0) }
	case "memmem": copy(a[n-4:], "abcd"); w := []byte("abcd"); for i := 0; i < loops; i++ { t += bytes.Index(a[:n], w) }
	case "sha1": for _, x := range sha1.Sum(a[:n]) { t = t*31%1000000007 + int(x) }
	case "base64": base64.StdEncoding.Encode(b, a[:n]); t = base64.StdEncoding.EncodedLen(n); t += int(b[t/2])
	default:
		p := make([][]byte, 1024); x := 1
		for i := 0; i < 200000; i++ { x = (x*1103515245 + 12345) % 2147483648; j, s := x/65536%1024, 16+x/256%3000
			if p[j] == nil { p[j] = make([]byte, s); p[j][0] = 1; t += s } else if x/4194304%4 == 0 { q := make([]byte, len(p[j])+s); copy(q, p[j]); p[j] = q; t += int(q[0]) } else { p[j] = nil } }
	}
	return t
}
func main() {
	v := os.Args
	if v[1] == "serve" { l, err := net.Listen("tcp4", "127.0.0.1:"+v[2]); if err != nil { panic(err) }; fmt.Println("ready")
		for { c, err := l.Accept(); if err != nil { continue }; go func() { defer c.Close(); b := make([]byte, 65536); for { n, err := c.Read(b); if n > 0 { if _, e := c.Write(b[:n]); e != nil { return } }; if err == io.EOF || err != nil { return } } }() } }
	if v[1] == "rss" { p := make([][]byte, 32768); for i := range p { p[i] = make([]byte, 2048); p[i][0] = 1 }; r := rss(); p = nil; debug.FreeOSMemory(); fmt.Println(r, rss()); return }
	n, _ := strconv.Atoi(v[2]); reps, _ := strconv.Atoi(v[3]); a, b := make([]byte, n+1), make([]byte, n*4/3+65)
	for ; reps > 0; reps-- { for i := range n { a[i], b[i] = 'x', 'x' }; a[n] = 0; t := time.Now(); s := run(v[1], a, b, n); fmt.Println(s, time.Since(t).Nanoseconds()) }
}
