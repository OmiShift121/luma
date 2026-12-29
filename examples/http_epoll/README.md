# Concurrent health checks on Linux

From a checkout, run this on Linux x86_64 or ARM64 with the full compiler.

```sh
./build/luma examples/http_epoll/main.lm 8080
```

In another terminal, ask for two checks over one connection.

```sh
curl -v -H 'Connection: keep-alive' http://127.0.0.1:8080/health http://127.0.0.1:8080/
```

Each reply contains `{"ok":true}` and a newline. Stop the server with Ctrl+C.
The [portable script](../scripts/http_server.lm) also runs on macOS and
Windows x64 and handles one connection at a time.

The listener binds to 127.0.0.1. One thread accepts up to 32 clients per
listener event. It tries one nonblocking read on each new socket. If the
whole request has arrived and the client wants to close, the server can
reply immediately without registering the socket with epoll.

For partial requests and keep-alive connections, `net.epollWait` reports
when more bytes arrive. Each ready socket gets one read per event. If a
client pauses, the server keeps its partial header and serves other clients.

## Read a watcher’s latest report

Follow the [Healthcheck demo](../healthcheck/README.md#serve-a-health-report)
to create the state directory. Pass its path to the same server.

```sh
./build/luma examples/http_epoll/main.lm 8080 --state-dir "$demo/reports" --max-age-ms 2000
```

Both routes return 200 only for a fresh report with zero failed checks.
A missing, invalid, expired or failing report returns 503. The server
reads a bounded local file on every request, including keep-alive requests.
Use a trusted local filesystem. A blocked file read can stall the event loop.

## Limits

- Use this as a local example. It only accepts HTTP/1.1 GET requests for
  `/` and `/health`, with a nonempty Host header, printable ASCII and CRLF.
  Header names can contain letters, digits and hyphens. It rejects
  Content-Length and Transfer-Encoding. Send one request at a time and
  wait for the whole reply before sending another.
- The server closes by default. Send `Connection: keep-alive` to reuse
  the socket for up to 64 requests. The static response uses a single write.
  The dynamic response allows up to four sends before closing the socket.
  There is no output queue or TLS.
- Each request has two seconds to finish its headers, including time
  between requests. Idle sockets are checked about every 50 ms.
- Each descriptor below 512 has a 2 KiB header slot in a 1 MiB buffer.
  Higher descriptors are closed. A header that fills its slot without
  a terminator gets a 431 response.

See the [latency comparison](../../bench/compare/http/README.md#slow-headers)
for a way to test 128 clients alongside a slow peer.
