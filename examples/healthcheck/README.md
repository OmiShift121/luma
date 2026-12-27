# Healthcheck

Check whether a local worker is making progress, a service is ready, an export
contains data or a queue has grown too large. Each invocation reads a config,
reports every check and exits. Use it from cron, Task Scheduler or a service
manager. The program only reads local files and runs no external commands.

## Build and try it

Use the full Luma compiler (0.10.2 or later). From this directory, run

```sh
luma test
luma build --release
./build/release/healthcheck --check sample.conf
```

On Windows the executable is `build\release\healthcheck.exe`. The sample
describes a web service and an import worker. The `--check` flag validates the
configuration without opening the service files.

For a self-contained demonstration on Linux or macOS, run these commands in
the same directory. The worker's counter stays at 7, so the command should
exit with code 1.

```sh
demo=$(mktemp -d)
cp sample.conf "$demo/"
mkdir "$demo/state"
printf 'ready\n' > "$demo/state/web.status"
printf '7\n' > "$demo/state/importer.count"
printf 'id\n' > "$demo/state/export.csv"
: > "$demo/state/pending jobs"
./build/release/healthcheck --window-ms 250 "$demo/sample.conf"
```

```text
web  ready  ok
importer  heartbeat  insufficient_progress  observed=0 threshold=1
last-export  min-bytes  ok  observed=3 threshold=1
backlog  max-bytes  ok  observed=0 threshold=1048576
1 of 4 failed
```

## Configure checks

Write one check per line in the form `name kind argument path`. Use spaces or
tabs between fields. Blank lines and lines beginning with `#` are ignored.
The path takes the rest of the line, so embedded spaces need no quotes.
Relative paths start in the directory containing the config. See
[sample.conf](sample.conf).

| Kind | Argument | Passes when |
| --- | --- | --- |
| `ready` | Expected token | The trimmed file contents match the token exactly. |
| `heartbeat` | Minimum increase, at least 1 | The second counter value exceeds the first by at least this amount. |
| `min-bytes` | Minimum size | The regular file is at least this many bytes long. |
| `max-bytes` | Maximum size | The regular file is at most this many bytes long. |

Choose a unique name per check. Names and readiness tokens use 1–64 ASCII
letters, digits, hyphens, underscores or dots. Counters and thresholds use
1–19 decimal digits in the range 0 through 9223372036854775807. A missing
file, an invalid counter or a counter reset fails the check. Configs hold
up to 128 checks in 16 KiB. Counter and readiness files hold up to 128 bytes
each. Embedded NUL bytes in these text files are rejected.

## Schedule it

```text
healthcheck [--json] [--check] [--window-ms N] CONFIG
```

All heartbeats share one wait of 1–60000 ms (default 1000). Without
heartbeats the program skips the wait. Pick a window longer than the normal
interval between updates. Have the worker increment a counter when it makes
progress, write the new value to a sibling temporary file, then rename it
over the old file. A static readiness marker can outlive its writer. Pair it
with a heartbeat if the process must also be alive.

Use `--json` for one JSON object on stdout. Results include the name, kind and
status of every check. Numeric measurements also include `observed` and
`threshold`. The report omits paths and file contents. Exit codes are 0 for
success, 1 for failed checks, and 2 for invalid arguments or configuration.
A configuration error includes a line number, or 0 for file and usage errors.

Run against trusted local paths. A blocked filesystem can exceed the sampling
window, so set a separate timeout in your scheduler. The Windows runtime uses
ANSI paths for some filesystem operations. Use ASCII paths for portability.

## Integration tests

From the repository root, run

```sh
python3 examples/healthcheck/tests/integration.py --luma build/luma
```

The tests build all four combinations of debug, release, default and
single-core execution inside a temporary directory. Add
`--target linux-arm64 --runner qemu-aarch64` to exercise the ARM64 build.
