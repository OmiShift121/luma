// Exercise one loopback route with persistent HTTP/1.1 connections.
// Count only complete replies with the preflight status and entire body.
package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"strconv"
	"sync"
	"time"
)

func number(s string) int {
	n, err := strconv.Atoi(s)
	if err != nil || n <= 0 {
		log.Fatalf("expected positive number, got %q", s)
	}
	return n
}

func check(err error) {
	if err != nil {
		log.Fatal(err)
	}
}

type sample struct {
	count   int
	latency [100001]int
}

func (s *sample) percentile(p int) int {
	sum := 0
	for us, n := range s.latency {
		sum += n
		if sum*100 >= s.count*p {
			return us
		}
	}
	panic("empty histogram")
}

func main() {
	if len(os.Args) != 9 {
		log.Fatal("port connections depth warm-ms ms request-file status body-file")
	}
	addr := net.JoinHostPort("127.0.0.1", os.Args[1])
	clients, depth := number(os.Args[2]), number(os.Args[3])
	warm, run := time.Duration(number(os.Args[4]))*time.Millisecond, time.Duration(number(os.Args[5]))*time.Millisecond
	req, err := os.ReadFile(os.Args[6])
	check(err)
	status := number(os.Args[7])
	expected, err := os.ReadFile(os.Args[8])
	check(err)
	batch := bytes.Repeat(req, depth)
	var ready sync.WaitGroup
	ready.Add(clients)
	goNow := make(chan struct{})
	finished := make(chan *sample, clients)
	var start, deadline time.Time
	for i := 0; i < clients; i++ {
		go func() {
			sock, err := net.DialTimeout("tcp4", addr, 3*time.Second)
			check(err)
			defer sock.Close()
			check(sock.SetDeadline(time.Now().Add(warm + run + 5*time.Second)))
			reader := bufio.NewReader(sock)
			s := new(sample)
			ready.Done()
			<-goNow
			for {
				sent := time.Now()
				if !sent.Before(deadline) {
					break
				}
				n, err := sock.Write(batch)
				check(err)
				if n != len(batch) {
					log.Fatal("short write")
				}
				for j := 0; j < depth; j++ {
					r, err := http.ReadResponse(reader, nil)
					check(err)
					body, err := io.ReadAll(io.LimitReader(r.Body, int64(len(expected)+1)))
					check(err)
					check(r.Body.Close())
					if r.StatusCode != status || !bytes.Equal(body, expected) || r.Close {
						log.Fatalf("unexpected reply %d %q close=%v", r.StatusCode, body, r.Close)
					}
					now := time.Now()
					if !sent.Before(start) && now.Before(deadline) {
						s.count++
						s.latency[min(now.Sub(sent).Microseconds(), 100000)]++
					}
				}
			}
			if s.count == 0 {
				log.Fatal("connection returned no timed responses")
			}
			finished <- s
		}()
	}
	ready.Wait()
	start = time.Now().Add(warm)
	deadline = start.Add(run)
	close(goNow)
	var total sample
	for i := 0; i < clients; i++ {
		s := <-finished
		total.count += s.count
		for j, n := range s.latency {
			total.latency[j] += n
		}
	}
	result, err := json.Marshal(map[string]any{"requests": total.count, "rps": float64(total.count) / run.Seconds(), "p50_us": total.percentile(50), "p99_us": total.percentile(99)})
	check(err)
	fmt.Println(string(result))
}
