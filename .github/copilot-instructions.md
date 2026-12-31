Review the diff against the documented Luma language and CLI. For compiler
changes, check that debug and release preserve the same safety checks,
diagnostics and runtime results. Look for a small regression test on the
affected targets. For benchmarks, check that inputs, algorithms, measured
work, output validation and flags are comparable.

For runtime and packaging changes, use NOTICE and docs/licensing.md to
check emitted material, third-party notices and matching source archives.
Report concrete findings with paths and a small reproducer when possible.
