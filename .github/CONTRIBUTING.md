# Contributing to Luma

For a bug, [open an issue](https://github.com/luma-lang/luma/issues/new/choose)
with the smallest program that shows the problem. If the bug could put
users or their data at risk, follow the [security policy](SECURITY.md).
Please follow the [code of conduct](CODE_OF_CONDUCT.md) in discussions
and reviews.

For a language change, show an example of the code you want to write.
Check the [language reference](../docs/ai/) and
[roadmap](../docs/architecture/roadmap.md) for related work.

## Test a fix

Follow the [build instructions](../README.md#build-from-source).
On Linux x86-64, run these commands from the repository root.

```sh
make
./build/luma examples/scripts/hello.lm
make test
```

The [compiler overview](../docs/architecture/overview.md) maps the stages
from source to executable. Add a test that fails before your fix and
passes afterward.

| What went wrong | Where to put the test |
| --- | --- |
| A program prints the wrong result | Add a `.lm` file and matching `.out` in [tests/run](../tests/run/). |
| The compiler accepts invalid code | Add a `*_fail.lm` case in [tests/diagnostics](../tests/diagnostics/) or [tests/safety](../tests/safety/). |
| A runtime check fails | Add a case in [tests/runtime](../tests/runtime/) with the expected debug and release diagnostics. |
| A command behaves incorrectly | See [tests/cli](../tests/cli/) and wire the case into the relevant test runner. |

## Send a pull request

Explain the change and list the commands you ran. For platform fixes,
distinguish the machine running the compiler from the target running its
output. Mention any checks you could only cross-compile.

Keep safety checks effective in debug and release builds. For performance
changes, use the [benchmark guide](../bench/compare/) and report timings
and binary sizes before and after the change. Verify the outputs match.

Update the reference and examples when behavior changes. Read the
[contribution terms](../docs/licensing.md#contributing-code), especially
if a patch changes both the compiler and runtime code that ships in
compiled programs. Identify any imported code and retain its notices.
