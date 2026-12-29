# Static JSON on the HTTP worker example

The [Luma server](https://github.com/luma-lang/luma/blob/019549d/examples/http_fast/main.lm)
and [Elysia on Bun](server.ts) both serve `GET /json` over loopback HTTP/1.1.
The client checks the status, content type, length and all 27 body bytes of
`{"message":"Hello, World!"}` before counting a reply.

The two servers do different amounts of work. The Luma example handles a
small set of GET routes. It can send prebuilt replies for a batch of
identical requests. Elysia serves a static Response. Bun includes Date
and ETag headers. Each request is 63 bytes. The complete replies measured
98 bytes on Luma and 161 bytes on Elysia. This test excludes TLS, database
access and application logic.

## Reproduce the comparison

Follow the [setup instructions](README.md#run-it), then run these commands
in `bench/compare/http/elysia`. Choose available, separate server and
client cores on your machine. Each server process listens on its own port
and uses one core. The client distributes connections across the ports.

```sh
python3 run.py --example http_fast --server-cpus 4 --client-cpus 8 9 10 11 12 13 14 15 \
  --clients 8 --depth 1 --warm-ms 250 --ms 1000 --json /tmp/fast-eight.json
python3 run.py --example http_fast --server-cpus 4 --client-cpus 8 9 10 11 12 13 14 15 \
  --clients 64 --depth 16 32 64 --warm-ms 250 --ms 1000 --json /tmp/fast-single.json
python3 run.py --example http_fast --server-cpus 0 1 2 3 --client-cpus 8 9 10 11 12 13 14 15 \
  --clients 64 --depth 16 --warm-ms 250 --ms 1000 --json /tmp/fast-four.json
python3 run.py --example http_fast --server-cpus 0 1 2 3 4 5 6 7 --client-cpus 8 9 10 11 12 13 14 15 \
  --clients 128 --depth 1 16 --warm-ms 250 --ms 1000 --json /tmp/fast-multi.json
```

Depth is the number of outstanding requests per connection. Depth 1
disables pipelining. Each command repeats the same request, changes the Host
value, then varies the lengths of Host and X-Request-ID. The alternating
route test only applies to the [health example](README.md) because
`http_fast` serves different bodies on `/` and `/json`.

## Measurements

The tables show median and minimum requests per second across [six rounds
per case](http_fast.csv) on Linux x86-64 with a Ryzen 9 5950X. Each round
alternates which server runs first. The compiler at `019549d` built Luma
with `--release --single-core` and safety checks enabled. Elysia 1.4.34 ran
on Bun 1.5.0. GCC 16.2 built the client with `-O3 -pthread`.

## Repeated GET

| Workers | Clients | Depth | Luma median / min | Elysia median / min |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 8 | 1 | 135,756 / 119,443 | 117,514 / 105,920 |
| 1 | 64 | 16 | 1,871,410 / 1,806,184 | 1,276,602 / 1,181,633 |
| 1 | 64 | 32 | 3,343,015 / 3,254,129 | 1,858,620 / 1,807,696 |
| 1 | 64 | 64 | 5,285,930 / 4,952,239 | 2,386,614 / 1,958,604 |
| 4 | 64 | 16 | 7,280,926 / 6,756,169 | 4,640,316 / 4,283,308 |
| 8 | 128 | 1 | 971,089 / 860,179 | 950,176 / 838,925 |
| 8 | 128 | 16 | 11,688,708 / 10,565,000 | 8,528,870 / 8,186,751 |

## Changing Host

| Workers | Clients | Depth | Luma median / min | Elysia median / min |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 8 | 1 | 132,634 / 126,721 | 124,487 / 118,576 |
| 1 | 64 | 16 | 1,660,513 / 1,013,672 | 1,265,931 / 856,933 |
| 1 | 64 | 32 | 2,766,952 / 2,519,463 | 1,855,815 / 1,792,144 |
| 1 | 64 | 64 | 3,882,504 / 2,421,953 | 2,346,162 / 1,378,099 |
| 4 | 64 | 16 | 6,309,065 / 5,691,615 | 4,767,989 / 4,355,605 |
| 8 | 128 | 1 | 1,003,670 / 932,011 | 926,132 / 843,839 |
| 8 | 128 | 16 | 12,239,460 / 11,129,153 | 8,946,800 / 8,738,627 |

## Changing field lengths

| Workers | Clients | Depth | Luma median / min | Elysia median / min |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 8 | 1 | 140,086 / 134,350 | 127,825 / 123,597 |
| 1 | 64 | 16 | 1,633,961 / 1,107,379 | 1,289,137 / 1,119,401 |
| 1 | 64 | 32 | 2,926,309 / 2,854,287 | 1,937,111 / 1,827,185 |
| 1 | 64 | 64 | 4,237,194 / 2,412,298 | 2,436,679 / 1,564,857 |
| 4 | 64 | 16 | 6,360,878 / 5,999,983 | 4,867,950 / 4,466,023 |
| 8 | 128 | 1 | 976,806 / 897,245 | 924,333 / 850,000 |
| 8 | 128 | 16 | 12,507,943 / 10,666,056 | 9,573,238 / 8,276,836 |
