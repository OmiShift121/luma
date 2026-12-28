# Language Race

This Linux x86-64 suite produces a 92-second film of 20 measurements and a 45-second vertical edit. Each full film has stereo audio, 60 frames per second and 22 chapters. The two portrait versions are 1080 × 1920. The two landscape versions are 3840 × 2160. Bun and Node.js run the same JavaScript program.

## Running the suite

Start at the Luma repository root. Use a new output directory for each measurement run. Choose four consecutive CPUs for the servers and reserve other CPUs for the clients. The commands below use CPUs 4 through 7 for the servers. Loopback tests create many short connections. Let the host's connection tracking recover between consecutive runs.

Dependencies include Python 3.11+, GCC, Rust, Go, Zig 0.15.2, JDK 21, .NET SDK 8, Node.js, Bun, taskset, curl, rsvg-convert, FFmpeg, ffprobe, Pillow with FreeType, NumPy and PyAV with libx264. The recorded versions are in `machine.json` in the output directory. Artwork comes from [Devicon v2.16.0](https://github.com/devicons/devicon/tree/v2.16.0), the Luma website favicon and [Outfit from Google Fonts](https://github.com/google/fonts/tree/main/ofl/outfit). The asset downloader saves the accompanying Devicon and Outfit licenses. Logos belong to their respective owners. The score is synthesized locally.

```sh
make -j6
out="$HOME/LumaRace-new"
work="$(mktemp -d)"
python3 bench/race/assets.py "$out"
python3 bench/race/measure.py "$out" --cpu 4
python3 bench/race/network.py "$out" --cpu 4
python3 bench/race/render.py "$out" "$work" --jobs 4
python3 bench/race/verify.py "$out"
```

For a quick server check, append `--smoke` to the network command. It saves separate data in `smoke.json`. Rendering can run independently from the saved measurements and assets. Use `--themes portrait-light` to produce just the light portrait and short edit. Use `--resume` with the same working directory only when the measurements, design and rendering code are unchanged. The source for every generated compute program is in `programs/`, and each network variant appears in `network/`.

## Reading the results

The top row and crown track the leaders by running median. Each round settles on its final median, and only that result scores. The balls bounce horizontally. Faster results move faster, with speeds compressed using a power curve to keep slower entries visible. Position reflects the animation phase. The timing measurements come from the numbers alongside each logo.

The first 16 rounds award 10 points to first place through 1 point to last. Each round has the same weight regardless of the size of a lead. Total points determine the podium, followed by wins and then alphabetical order for ties. The last four rounds are unscored because runtimes and packaging differ. A narrowly higher rank does not establish a statistically significant advantage. These results describe this workload and this host.

- **Compute and data, rounds 1–11.** The emitter translates a small subset of the Python reference in `kernels.py`. Each program starts three times on one CPU. Each launch must produce the same 154 checksums. Five warmups precede nine measured samples of each kernel per launch. The final median uses all 27 samples. Linux timestamps the write that completes each flushed line on a local Unix `SOCK_SEQPACKET` socket (`SO_TIMESTAMPNS`). Times include reporting overhead and contender scheduling jitter. Queued lines retain their timestamps when the reader wakes late. The timer uses realtime, so the runner rejects non-increasing timestamps and changes over 50 µs in the realtime-to-monotonic clock offset between launch and exit. Fibonacci alternates between 29 and 30. The programs use native integer types of differing widths within a common value range. JavaScript uses Number and typed arrays. Matrix multiplication uses double precision. Both sorts include input generation and order-sensitive checksums. The radix race uses the same two 8-bit passes everywhere. The separate `bench/compare/sort/radix.py` suite tests Luma's adaptive standard library sort.
- **Data details.** The text and JSON rounds include a file read and 16 passes. The integer parser assumes a valid compact flat JSON array of five-digit positive numbers. It does not implement general JSON validation. The allocation test grows a dynamic container and reads every element. File I/O uses 64 cached reads of a 32 KiB file and samples a byte from each read.
- **Sockets, rounds 12–16.** These are fixed-length loopback protocols using socket APIs. HTTP exchanges use an 11-byte response body. They omit routing, HTTP parsing, TLS and framework middleware. The C client verifies response bytes and EOF for fresh connections. It reports throughput and p99 latency for each run. Single-connection tests run sequential exchanges. The four-core round uses four separate pinned worker processes and divides 32 clients across their ports. Each contender gets seven warmed samples in rotating order. Linux socket flags, buffering and runtime schedulers differ by implementation. The client and kernel can limit throughput.
- **Extra measurements, rounds 17–20.** Startup is the median of 15 fresh launches of a print-42 program after warmup. The runner samples the Linux resident memory high-water mark (VmHWM) during each warmup and after the last timed answer. It reports the highest available reading across the three compute launches. If the process exits early, that reading can miss a late peak. If no reading is available, the result is N/A. Artifact size is the print program's native executable, Java class or .NET assembly, excluding separately installed runtimes. Builds use a warm toolchain and five timed source edits of equal width. The C# build uses `--disable-build-servers` to avoid leaving a background compiler on the benchmark CPU. This changes C# build times relative to runs with a shared compiler. Bun, Node.js and Python show N/A for artifact and build measurements.

The raw data is in `compute.json`, `network.json` and `checksums.json`. The two CSV files give all 200 placements and the final standings. Values in the video are rounded for display.
