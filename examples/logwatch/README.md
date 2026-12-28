# Logwatch

Check a service's error budget from one batch of HTTP request logs. Use a
rotated log for a scheduled report or feed in the records from a load test.
Logwatch reads standard input once, prints a summary at EOF and exits. It
keeps counts and a maximum latency. No URLs, addresses or raw log lines
appear in the report.

## Try it

From this directory, use the full Luma compiler (0.10.3 or later).

```sh
luma test
luma build --release
./build/release/logwatch < sample.txt
```

The sample exits with code 1. Two requests took over 500 ms. One of them
also returned HTTP 503, so it counts toward both metrics and uses only one
request from the budget.

```text
fail  2 bad requests out of 5  allowed=0  budget_bps=100
5xx=1  slow=2  limit_ms=500  max_ms=1201
```

To get a JSON report with a one-second limit and a 20% budget, run

```sh
./build/release/logwatch --json --limit-ms 1000 --budget-bps 2000 < sample.txt
```

On Windows, use `build\release\logwatch.exe` in Command Prompt.

## Prepare the log

Each line contains a status code, a space and a duration in seconds.
For example, `200 0.025` means the request succeeded in 25 ms. To produce
this format with [NGINX](https://nginx.org/en/docs/http/ngx_http_log_module.html#log_format),
define the format in the `http` block and add the log alongside the existing
`access_log` directives for the service.

```nginx
log_format timings '$status $request_time';
access_log /var/log/nginx/timings.log timings;
```

Use ASCII text with status codes 100–599, one to nine digits before the
decimal point and exactly three after it. Both LF and CRLF work. The last
line can end at EOF. Blank lines and extra fields count as invalid records.

## Choose a budget

| Option | Default | Meaning |
| --- | --- | --- |
| `--limit-ms N` | 500 | A request is slow when it takes longer than N milliseconds, from 0 to 999999999. |
| `--budget-bps N` | 100 | Allow N bad requests per 10000 valid requests, from 0 to 10000. |
| `--json` | off | Print one JSON object for a scheduler or test runner. |

Each 5xx or slow request counts once as bad. The allowance rounds down to
whole requests. A 1% budget allows one bad request in 100 and zero in 99.
Fast 4xx responses stay within budget.

Exit code 0 means the batch passed. Code 1 means it exceeded the budget.
Code 2 means invalid options, empty input or malformed records. Data errors
take precedence over budget failures. The counters describe valid records,
`invalid` counts rejected lines and `first_invalid_line` gives the first
rejected line number starting at 1, or 0 if none were rejected.

Use trusted text logs. Luma's `fs.readLine()` buffers a whole line, strings
end at a NUL byte and a read error can look like EOF. Check the producer's
exit code when piping logs. For long streams on Linux ARM64 and Apple
Silicon, use Luma 0.10.4 or later to reuse memory between records.

## Integration tests

Run these from the repository root.

```sh
python3 examples/logwatch/tests/integration.py --luma build/luma
python3 examples/logwatch/tests/integration.py --luma build/luma --target linux-arm64 --runner qemu-aarch64
```

Both commands exercise debug and release builds in default and single-core
modes. On native Linux x86_64 the tests also feed one million requests to
each build under an 8 MiB address space limit.
