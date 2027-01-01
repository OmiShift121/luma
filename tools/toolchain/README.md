# Download a Luma compiler

Run this optional Python 3.9+ tool from a trusted Luma checkout. Pick
the computer that will **run the compiler**. You can download a compiler
for a second machine without running it on the first one.

```sh
python3 tools/toolchain/install.py 0.11.0 --list
python3 tools/toolchain/install.py 0.11.0 linux-x86_64 --into .tools/0.11.0
.tools/0.11.0/luma --version
.tools/0.11.0/luma examples/scripts/hello.lm
```

For Windows x64, run the following in PowerShell.

```powershell
python tools/toolchain/install.py 0.11.0 windows-x86_64 --into .tools/0.11.0
.\.tools\0.11.0\luma.exe --version
```

The list comes from the [checksums](0.11.0.sha256) committed here.
Only an explicit install without `--offline` contacts GitHub. The tool
verifies the exact bytes before creating `luma` or `luma.exe` in your
chosen directory. It leaves existing files, your PATH and your editor
settings alone. Use a separate directory per host and version on a
filesystem with hard link support.

To install offline, put an unmodified release file such as
`luma-linux-x86_64` in a local directory. Keep its original name.

```sh
python3 tools/toolchain/install.py 0.11.0 linux-x86_64 --offline downloads --into .tools/offline
```

Use the [release page](https://github.com/luma-lang/luma/releases/tag/v0.11.0)
to compare the asset names. The full compiler and the smaller self-hosted
builds differ in supported features. On Apple Silicon use `macos-x86_64`
with Rosetta for the full compiler. Native library projects also need
a C linker and the library's development files. The compiler download
does not provide an SDK, a linker or system libraries.

For Luma 0.11.0, select `macos-x86_64` to install the verified
`luma-macos-intel` binary. The first file labeled `luma-macos-x86_64`
on that release contains ARM64 code. Use the
[corrected checksums](https://github.com/luma-lang/luma/releases/download/v0.11.0/SHA256SUMS-corrected.txt)
for offline installation.

## Verify a change

Run `python3 -B tools/toolchain/test_install.py` for offline checks.
The [fresh image tests](../../tests/cli/libc-images/) run the Linux
x86-64 binary with and without native tools. Use a compiler built from
the current checkout as the first argument to those tests.

When adding a release, compare the published `SHA256SUMS.txt` with
the GitHub release asset digests and save the reviewed list here as
`VERSION.sha256`. Run the tests and verify the actual downloads before
updating the examples. The pinned hashes detect mismatched downloads.
They depend on the integrity of this checkout.

## Redistributing a compiler

Use the license and notices from the exact release you downloaded.
[Version 0.10.11](https://github.com/luma-lang/luma/blob/v0.10.11/LICENSE)
was published under MIT. To redistribute a GPL build, keep its license,
notices and [matching source](../../docs/licensing.md#shipping-a-compiler)
available alongside the binary.
