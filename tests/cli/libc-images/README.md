# Test native linking on Debian and Alpine

On x86-64 Linux, install rootless Podman, bubblewrap, GNU tar and Bash.
Run these commands as an ordinary user from the repository root.

```sh
make
bash tests/cli/libc-images/run.sh "$PWD/build/luma"
```

To also check a downloaded Linux x86-64 release, pass the verified
executable as the second argument.

```sh
bash tests/cli/libc-images/run.sh "$PWD/build/luma" /path/to/luma-linux-x86_64
```

The release must build a standalone program that prints `42` in each
bare image. Building the C example with `-lc` must fail until `cc` and
the development packages are available. Then it must print `6` using
the distribution's native loader. This check works with v0.10.11,
which predates `--libc`.

The script downloads two official images pinned by digest. It extracts
each root filesystem separately, verifies that missing linkers cause
the build to fail, then downloads the distribution's current compiler
and binutils packages. Only the temporary images receive packages.
Podman uses separate temporary storage. The script deletes its working
directory on exit. Network access is required.

| Base image | Successful builds | Expected failures |
| --- | --- | --- |
| Debian 13 slim | glibc and musl, each dynamic and static | glibc-only object linked against musl |
| Alpine 3.23 | musl, dynamic and static | glibc link, glibc-only object linked against musl |

Each native executable calls C `strlen` and must print `6`. The test checks the
interpreter path on dynamic outputs and verifies that static executables
have no interpreter. It builds a small object on Debian that references
`gnu_get_libc_version`. Both musl toolchains must diagnose that missing
symbol and leave no executable.

Debian packages are unpacked without running their installer scripts, so
the test supplies the usual `cc` alias if needed. Alpine's native GCC
targets musl. If the distribution lacks the `musl-gcc` command, the test
checks `gcc -dumpmachine` for a musl target before adding a temporary
alias. Luma requires that explicit driver name for `--libc musl`.

For a local test with both toolchains already installed, run
`python3 tests/cli/libc.py ./build/luma`.
