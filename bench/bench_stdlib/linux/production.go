// Go standard library only. ChaCha20-Poly1305 needs an additional module.
package main

import (
	"bytes"
	"compress/gzip"
	"crypto/aes"
	"crypto/cipher"
	"crypto/ecdh"
	"crypto/sha512"
	"encoding/binary"
	"encoding/hex"
	"fmt"
	"hash/crc32"
	"io"
	"os"
	"time"
)

func check(err error) {
	if err != nil {
		panic(err)
	}
}

func main() {
	data := bytes.Repeat([]byte("Luma-Zero-Dependency-Pure-Assembly-Production-Benchmark-2026!! "), 2048)[:65536]
	var gz bytes.Buffer
	start := time.Now()
	for i := 0; i < 128; i++ {
		gz.Reset()
		w := gzip.NewWriter(&gz)
		_, err := w.Write(data)
		check(err)
		check(w.Close())
	}
	fmt.Println("gz_enc", time.Since(start).Nanoseconds())
	check(os.WriteFile("encoded.gz", gz.Bytes(), 0600))
	decoded := make([]byte, len(data)+1)
	start = time.Now()
	for i := 0; i < 128; i++ {
		r, err := gzip.NewReader(bytes.NewReader(gz.Bytes()))
		check(err)
		n, err := io.ReadFull(r, decoded)
		if n != len(data) || err != io.ErrUnexpectedEOF {
			panic("invalid decompressed length")
		}
		check(r.Close())
	}
	fmt.Println("gz_dec", time.Since(start).Nanoseconds())
	check(os.WriteFile("decoded", decoded[:len(data)], 0600))
	var total uint64
	start = time.Now()
	for i := 0; i < 4096; i++ {
		total += uint64(crc32.ChecksumIEEE(data))
	}
	fmt.Println("crc32", time.Since(start).Nanoseconds(), total)

	key := []byte{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16}
	iv := make([]byte, 12)
	block, err := aes.NewCipher(key)
	check(err)
	gcm, err := cipher.NewGCM(block)
	check(err)
	out := make([]byte, 0, len(data)+gcm.Overhead())
	start = time.Now()
	for i := 0; i < 1024; i++ {
		binary.BigEndian.PutUint16(iv[10:], uint16(i))
		out = gcm.Seal(out[:0], iv, data, nil)
	}
	fmt.Println("aes_gcm", time.Since(start).Nanoseconds())
	check(os.WriteFile("aes_gcm", out, 0600))

	seed, err := hex.DecodeString("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")
	check(err)
	var pub []byte
	start = time.Now()
	for i := 0; i < 1000; i++ {
		k, err := ecdh.X25519().NewPrivateKey(seed)
		check(err)
		pub = k.PublicKey().Bytes()
	}
	fmt.Println("x25519", time.Since(start).Nanoseconds())
	check(os.WriteFile("x25519", pub, 0600))
	var digest [48]byte
	start = time.Now()
	for i := 0; i < 512; i++ {
		digest = sha512.Sum384(data)
	}
	fmt.Printf("sha384 %d %x\n", time.Since(start).Nanoseconds(), digest)
}
