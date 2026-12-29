# Watch a Linux service’s memory and open files

Use Python 3 to sample one or more running processes without rebuilding
or restarting them. From the repository root, replace the two numbers
below with the PIDs of your watcher and HTTP reader.

```sh
python3 -B tools/memory/sample.py 1234 1235 --seconds 30 --interval-ms 250 > resources.jsonl
python3 -B tools/memory/sample.py 1234 --seconds 10 --summary-only
```

The sampler reads [Linux procfs](https://docs.kernel.org/filesystems/proc.html).
It requires access to the target processes. Each PID gets a separate
series of JSON lines and a final summary when the process exits or the
duration ends. Omit `--seconds` to follow the processes until they exit.
The sampler holds a directory handle for each PID. Start a new run to
observe a replacement service after a restart.

| Field | What it measures |
| --- | --- |
| `rss_kib` | Current resident memory from `smaps_rollup`, with `VmRSS` as a fallback. `rss_source` shows which was available. |
| `vmhwm_kib` | The kernel’s peak RSS from `status`. It can include activity before monitoring started. |
| `fds`, `threads` | Open file descriptors and the number of threads at sampling time. |
| `ms`, `cpu_ticks` | Elapsed wall time since monitoring began and cumulative user plus system CPU ticks. |
| `pid`, `ppid`, `start_ticks`, `state` | Process ID, parent ID, process start in ticks since boot and current state. |

The summary gives the first and last samples, the largest observed value
of each resource and CPU milliseconds between those samples. A missing
counter is `null`. Reads happen at slightly different times, and Linux
can update RSS counters asynchronously. The kernel high-water mark and
the largest sampled RSS can differ. Sampling can miss brief peaks.

Compare idle, busy and idle periods under the same load. For example,
opening six persistent HTTP connections should raise the reader’s file
descriptor count by six. Closing them should bring it back down. These
process measurements cannot identify individual heap allocations or
establish whether the program leaked memory.

## Verify with Healthcheck

On Linux x86-64, the test builds the [watcher and HTTP reader](../../examples/healthcheck/README.md#serve-a-health-report)
in a temporary directory, checks the descriptor changes above and runs
the existing paced HTTP scenario. It also exercises process exit, the
sampling deadline, unavailable counters and invalid arguments.

```sh
make
python3 -B tools/memory/test.py --luma ./build/luma
```
