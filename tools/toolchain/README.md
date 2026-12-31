# Download a Luma compiler

Run this optional Python 3.9+ tool from a trusted Luma checkout. Omit the
host or write `native` to select a compiler for this computer. An explicit
host skips detection, so you can also install for another machine.

```sh
python3 tools/toolchain/install.py 0.10.11 --list
python3 tools/toolchain/install.py 0.10.11 --into .tools/0.10.11
.tools/0.10.11/luma --version
.tools/0.10.11/luma examples/scripts/hello.lm
```

**Compiler features:** The x86_64 releases provide the full compiler.
Other hosts get a self-hosted compiler with a smaller language subset.
Automatic selection warns on stderr when it picks one of these.

On Apple Silicon, even Python under Rosetta selects `macos-arm64`.
For the full compiler, use `macos-x86_64` explicitly. It runs under
Rosetta and defaults to ARM64 output on Apple Silicon. The installer
chooses the **compiler executable**. Use `luma build --target` to choose
the architecture of your program.

When Python reports x86_64 on macOS, either a positive Rosetta probe or
ARM64 hardware support selects Apple Silicon. Intel requires both `sysctl`
queries to complete and report zero or an absent key. If a probe fails and
neither confirms Apple Silicon, specify the host explicitly.

On Windows, `IsWow64Process2` identifies the native architecture even
under x64 emulation on ARM64. If the API is unavailable or fails, the
installer checks `PROCESSOR_ARCHITEW6432`, then Python's machine report.

For an explicit Windows x64 install in PowerShell:

```powershell
python tools/toolchain/install.py 0.10.11 windows-x86_64 --into .tools/0.10.11
.\.tools\0.10.11\luma.exe --version
```

The list comes from the [checksums](0.10.11.sha256) committed here.
`--list` works offline and skips detection. Only an install command
without `--offline` contacts GitHub. Builds never invoke this tool.
If the host is unknown, ambiguous, big-endian or missing from the pinned
release, automatic selection stops before downloading. The tool
verifies the exact bytes before creating `luma` or `luma.exe` in your
chosen directory. It leaves existing files, your PATH and your editor
settings alone. Use a separate directory per host and version on a
filesystem with hard link support.

To install offline, put an unmodified release file such as
`luma-linux-x86_64` in a local directory. Keep its original name.

```sh
python3 tools/toolchain/install.py 0.10.11 linux-x86_64 --offline downloads --into .tools/offline
```

Use the [release page](https://github.com/luma-lang/luma/releases/tag/v0.10.11)
to compare the asset names. Native library projects also need
a C linker and the library's development files. The compiler download
does not provide an SDK, a linker or system libraries.

## Verify a change

Run `python3 -B tools/toolchain/test_install.py` for offline checks.
These simulate host reports for all 12 labels, including Windows emulation
and macOS translation probes, and install fixture bytes. They do not run
release binaries or verify the architecture of generated programs.
The [fresh image tests](../../tests/cli/libc-images/) run the Linux
x86-64 binary with and without native tools. Use a compiler built from
the current checkout as the first argument to those tests.

When adding a release, compare the published `SHA256SUMS.txt` with
the GitHub release asset digests and save the reviewed list here as
`VERSION.sha256`. Run the tests and verify the actual downloads before
updating the examples. The pinned hashes detect mismatched downloads.
They depend on the integrity of this checkout.
