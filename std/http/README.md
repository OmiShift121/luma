# `std/http` — High-Throughput HTTP/1.1, HTTP/2 & HTTP/3 Module

Zero-allocation native HTTP/1.1, HTTP/2 (`h2c`), and HTTP/3 (QUIC/QPACK over UDP) modules written in pure Luma.

## Modules

- `http2.lm`: RFC 9113 HTTP/2 binary frame parser/encoder (`HEADERS`, `DATA`, `SETTINGS`, `PING`, `GOAWAY`, `WINDOW_UPDATE`), RFC 7541 HPACK static-table + literal + Huffman decoder (`h2IsPreface`, `h2WriteServerSettings`, `h2ProcessFrames`). Verified with `curl --http2-prior-knowledge` (`nghttp2`).
- `http3.lm`: RFC 9000 QUIC v1 variable-length integer codec (`quicEncodeVarint`, `quicDecodeVarint`) & Short-Header `STREAM` packet framing, RFC 9114 HTTP/3 `HEADERS`/`DATA` frames, and RFC 9204 QPACK static/literal field codec over non-blocking UDP (`h3ProcessDatagram`). Operates in cleartext QUIC framing mode (ready for plugging in a TLS 1.3 / AEAD cipher layer for internet-facing HTTPS/3).
- `server.lm`: Unified multi-protocol server (`serveMulti(port, workers)`) that auto-detects HTTP/1.1 vs HTTP/2 on the same TCP port while simultaneously serving HTTP/3 over UDP in the same `kqueue`/`epoll` event loop.

## Usage

```sh
./build/luma build --release examples/http_multi/main.lm -o /tmp/http_multi
/tmp/http_multi 8080 1

# HTTP/1.1
curl http://127.0.0.1:8080/
# HTTP/2 (h2c)
curl --http2-prior-knowledge http://127.0.0.1:8080/json
curl --http2-prior-knowledge http://127.0.0.1:8080/id/42069
```
