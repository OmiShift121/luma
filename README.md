# The Luma programming language

[Get started](https://luma-lang.org/learn/get-started/) · [Language tour](https://luma-lang.org/learn/tour/) · [Reference](docs/ai/) · [Releases](https://github.com/luma-lang/luma/releases)

Luma is a systems programming language with TypeScript-style syntax.
You can run a single file, build a native application for Linux, macOS or
Windows, or write [firmware](docs/ai/parts/baremetal.md). This repository
contains the compiler, standard library, formatter and language server.

## Try Luma

[Install Luma](tools/toolchain/) and save this program as `total.lm`.

```ts
const scores = [12, 8, 15, 4];
let total = 0;
for (const score of scores) {
    total += score;
}
println(total);
```

Run `luma total.lm`. It prints `39`. For a project with a manifest and
tests, run `luma new hello`, then `cd hello` and `luma run`.

The [lessons](docs/human/learn/) cover language basics and walk through
a few projects. You can also explore a [health monitor](examples/healthcheck/),
a [desktop chat client](examples/chat/) or a [small kernel](examples/mini_os/).

## Build from source

On Linux x86-64, install Make and GNU binutils. On macOS, install the
Xcode Command Line Tools. On Windows x64, use the MSYS2 UCRT64 shell
with Make, binutils and GCC. Linux ARM64 also needs Python 3 and
`x86_64-linux-gnu-as`.

```sh
git clone https://github.com/luma-lang/luma.git
cd luma
make
./build/luma examples/scripts/hello.lm
```

The [main compiler](compiler/) supports the full language. The
[compiler written in Luma](compiler_selfhost/) supports a smaller
subset. Use `make dist-compilers` to build the latter for all 12 hosts.

## Getting help

See the [command reference](docs/ai/parts/cli.md), [package catalog](https://github.com/luma-lang/library)
and [VS Code extension](https://github.com/luma-lang/luma-vscode).
For a bug report, [open an issue](https://github.com/luma-lang/luma/issues/new)
with a small example, your operating system, the command you ran and
the output of `luma -vV`.

## Contributing

Read the [compiler overview](docs/architecture/overview.md) and
[roadmap](docs/architecture/roadmap.md). Include a regression test with
a fix and run `make test` on Linux. For platform-specific changes,
tell reviewers which hosts and targets you tested. Check the
[contribution terms](docs/licensing.md#contributing-code) before sending a patch.

## Performance

The [benchmark guide](bench/compare/) explains how to run matched C,
Rust and Luma workloads and check their output. See the latest
[access log](bench/compare/logs/#checked-byte-loops-on-x86-64),
[sort](bench/compare/sort/#slice-checks-in-the-verification-loop) and
[HTTP](bench/compare/service/results.md#copying-strings-into-response-buffers)
measurements for timings and raw samples. The [Calx and Blood
comparison](bench/compare/calx/) covers builds, numeric code, binary search
and log parsing. [Earlier results](bench/results.md) include measurements
on Apple Silicon.

## License

The combined compiler is available under [GPL-3.0-or-later](LICENSE).
The [standard library](std/), runtime and generated starter code use
the [MIT license](LICENSES/MIT.txt). You can use Luma to build and sell
proprietary software. See [NOTICE](NOTICE) for existing MIT rights,
exceptions and distribution requirements.

See [authors](AUTHORS.md), [attribution and origin](ADDITIONAL_TERMS.md)
and [use of the Luma name and logo](TRADEMARK.md).
