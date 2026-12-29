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

## Pipeline static requests

To send several GETs before waiting for a reply, restart the example with
`--pipeline`. This mode serves the fixed JSON response on both routes.
The server rejects combining it with `--state-dir`.

```sh
./build/luma examples/http_epoll/main.lm 8080 --pipeline
```

In another terminal, send two requests in one write. The last request
asks the server to close the connection.

```sh
printf 'GET /health HTTP/1.1\r\nHost: localhost\r\n\r\nGET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n' | nc 127.0.0.1 8080
```

Expect two 200 responses in order. In this mode a connection stays open
until the client asks to close, an error occurs or the idle deadline
expires. Each event reads up to 8 KiB. The server sends up to 64 replies
at a time and closes on a short write. It keeps an incomplete header or
up to two validated GETs of at most 1 KiB each in the socket’s 2 KiB slot.
A complete request can still use the full 2 KiB.

The server skips matching eight-byte blocks at the start of a request,
then compares the rest byte by byte. It can reuse a previous parse when
only printable bytes in ignored values change and Host remains nonempty.
Changes to framing, field names, the request line or Connection go through
the full parser. After three full parses in a single read, it parses
the remaining requests directly. This avoids comparing each request
against two earlier ones when field lengths keep changing.

If you adapt the server to route by Host or authenticate requests,
check those values on every GET.

## Limits

- Use this as a local example. It only accepts HTTP/1.1 GET requests for
  `/` and `/health`, with a nonempty Host header, printable ASCII and CRLF.
  Header names can contain letters, digits and hyphens. It rejects
  Content-Length and Transfer-Encoding. Unless you enable `--pipeline`, send
  one request at a time and wait for the whole reply before sending another.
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
