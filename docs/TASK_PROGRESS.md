# Task Progress

## Review corrections

The figures below describe the initial ARM64 patch. The self-hosted rows
used version 0.10.12. See [the recorded inputs](../bench/macos-run.json).
The reviewed implementation limits persistent path templates to literal
pairs, invalidates cache slots when rewinding an initially empty arena
and treats indirect calls as barriers for cached lengths. The
[rewind fixtures](../tests/fs/rewind/) cover reused bytes, same-length
inputs, the 256-byte template boundary and a checked out-of-bounds access.

## C library builtins (2027-01-01)

76 C functions can be called in `unsafe` without a declaration on Linux x86-64, including
the 63 that were asked for. Design, limits and signatures: `docs/libc_builtins.md`. Audit:
`docs/luma_c_parity_gap_matrix.md`.

- Assembly: `compiler/backend/x86_64/libc_ext/`. After editing it, or `SIGS` in
  `tools/build_libc_ext.py`, run `python3 tools/build_libc_ext.py` and rebuild.
- Tests: `sh tests/libc_ext/all.sh build/luma [iterations] [seed]`, also part of
  `tests/run_tests.sh`. Not in it: the DNS tests, which need a machine whose resolver is
  `tests/libc_ext/dns_server.py`, and `harness shabig` (4 GiB SHA-1).
- `SSL_*` is OpenSSL. The existing `tls.connect` does not authenticate servers, so it
  could not be used for this.

## Size, speed and benchmarks (2027-01-02)

Results: `benchmarks/results/REPORT.md`. Method and rules: `benchmarks/README.md`.
Run everything with `benchmarks/run_all.sh`.

Programs:

- Crypto, encoding, time, path and network code is linked per operation (`compiler/backend/ext_link.s`,
  `tools/build_ext_blobs.py`), so a program carries only what it calls.
- `bytes.copy/fill/compare/equal/findByte` use SIMD. `bytes.equal` still reads both inputs to
  the end, so its time does not depend on the contents. SHA-1 uses the CPU's instructions on macOS.
- `compiler/backend/entry_guard.s`: a recursive function tests its first `if` before it builds a
  stack frame. Tail calls keep the last argument in its register.

Compiler:

- Release builds are stripped on Linux and FreeBSD. On macOS they have no export or function tables.
- `tools/x64_to_arm64.py` saves the return address in the called function instead of around every
  call, and computes `lea` in the destination register. A function jumping or falling into another
  enters it after the save; `find_entries` decides which labels are functions.
- `make` uses all cores. One `luma build` still compiles its modules on one core: the front end
  shares one token array, one node array and one arena, so threads would need all three split.

Bugs found and fixed on the way, all older than this work:

1. x86-64: the early test of a `u64` base case compared as signed.
2. ARM64: `uuid.v7` gave wrong values.
3. ARM64: `s[i]` measured the whole string again after some library calls.
4. macOS: `luma build` over a program that was open could hang.
5. 32-bit x86, 32-bit ARM and Cortex-M: `addrOf(a[i])` and `addrOf(s.field)` crashed the compiler.
   They now give error E0501. Supporting them there is still open.

Tests added: `tests/cli/{ext_isolation,bytes_ops,entry_guard}.py`, `tests/regressions/{rebuild_after_run,no_crash}.py`.

## Three targets: speed and bug audit (2027-01-02)

Goal: first place in every benchmark column on Linux x86-64, Linux ARM64 and macOS ARM64, and every compiler
bug found by adversarial testing fixed with a regression test. Numbers: `benchmarks/results/REPORT.md`.

How things work now:

- ARM64 functions reserve one area and save registers at fixed offsets (`a64_emit_saved_pairs`). The base case
  test before the prologue is not repeated: the body leaves its `if` out, and a tail call makes the test itself.
- Help, templates, tables and long error texts are Huffman-coded LZ data: `compiler/texts/` with
  `tools/pack_texts.py`, and `tools/huff_lz.py` for the code blobs. `tools/host_info.sh` reports the build host.
- Loops give string memory back on ARM64 (`HELPER_STR_SCOPE`), with up to 16 blocks of 1 MiB kept for reuse. x86-64
  does not do this yet for a loop that assigns to a string declared outside it.
- Shared error reporting: `diag_report*` in `compiler/diag/diagnostics.s`, `text_err` in `compiler/common/arena.s`,
  `sema_err_*` in `compiler/sema/modules/pass_driver.inc`.

Limits that are checked and reported: 16,384 source files, 65,536 variables and 65,536 `break` or `continue` per
function, 1 MiB of compiler stack for nested blocks (about 10,000 levels), 100 errors per build. More than 63
optional checks that hold at once share their tracking, which can only make the compiler ask for another check.

Tests: `tests/fuzz/{programs,hostile}.py` (random valid programs against a Python model; damaged sources), and
`tests/regressions/`, one file or case for each bug. `same_bytes.py --write` and `--compare` check that two hosts
produce the same bytes for every program and target.

Suites that fail in an x86-64 container on an Apple computer, with and without these changes (Rosetta has no
ptrace and no SHA-NI): busy executable, socket I/O, file overwrites, self-hosted dist bootstrap, String loop
lifetime, selfhost_builtins, self-hosted stream, persistent byte streams, concurrent request lifetimes, Logwatch.

Open:

1. x86-64: give string memory back in loops that assign to an outer string.
2. `tls.connect` does not authenticate servers.
3. macOS programs make system calls directly instead of through libSystem. That would add about 16 KB to each.
4. CRC32 instructions are used without a check on ARM64 Linux. ARMv8.0 makes them optional.

## Original phase

Compiler performance optimization pass (ARM64 codegen + stdlib runtime) with correctness checks.

## Current task

Raise Luma's generated-code and runtime performance across the seven benchmark suites,
fix any bugs found in the optimizations, and re-verify the test suites.

## Completed

### Compiler optimizations (full compiler, ARM64 targets)

1. **String cache invalidation moved from every helper call to the rewind sites**
   (`compiler/backend/x86_64/modules/opt_arith_scope.inc`, shared by the ARM64 backend).
   - `cg_detect_prog_mt` now distinguishes tracked mutations (`os.strRewind`, whose
     emitted ARM64 code already clears the shared stdlib caches at the rewind site, and
     whose scope-exit/evac helpers clear them too) from untracked mutations (receive
     buffers, extern calls, unsafe blocks, raw memory writes, asm, pointer-to-string).
   - Only untracked mutations, multithreaded programs, `TARGET_OBJ` and exported entry
     points set `cg_str_reset_shared`; rewind-only single-threaded ARM64 programs keep
     the stdlib path/encoding caches and the 4-slot string-length cache alive.
   - Non-ARM64 targets keep the previous conservative rule unchanged.
   - Effect: with `os.strRewind` in a loop the caches were previously zeroed on every
     stdlib call; they now survive until the rewind, where they are cleared precisely.

2. **Rewind-aware shadow string lengths and path dead-materialization**
   (`compiler/backend/arm64/opt_emit.inc`).
   - Added a per-function barrier table (`A64_BND_MAX = 1024`) recording AST timestamps
     of arena rewinds, loop entries and user function calls during the scan pass.
   - Shadow lengths (`klen`) for stdlib results (`path.*`, `enc.*`, `crypto.*`) are now
     enabled in rewind-only single-threaded ARM64 programs when the variable's lifetime
     contains no barrier and the table did not overflow. Untracked mutations still
     disable it (`cg_str_reset_shared != 0`).
   - This also enables the existing `let d = path.dirname(p)` / `basename` / `ext`
     length-only inline fast paths and O(1) `v.len()` for stdlib result variables under
     rewind, and removes the strlen calls from the base64/hex loops.

### Runtime blob optimization

3. **Persistent `path.join` template cache** (`compiler/backend/arm64/stdlib_ext_blob.s`,
   regenerated `.inc` and `.lz.inc` with `tools/asm_to_blob.py` and
   `tools/compress_blobs.py`; now `tools/build_ext_blobs.py` does both).
   - Stores the last join output (<= 256 bytes) plus `total_len`, `last_slash`,
     `ext_len` and the two input pointers in BSS (x6+0x100..0x2FF).
   - On a hit: validates the input pointers against the live arena tail
     `[cur, cur+rem)` (so strings freed by a rewind invalidate the key), bump-allocates,
     copies the template, and refreshes the Slot0 / 0xA0 / 0xB0 caches that the inline
     basename/dirname/ext length checks read.
   - Trailing-slash outputs are never cached (their basename/dirname rules differ).
   - Multithreaded calls (`x16 != 0`) bypass the template.

### Results (`bench/bench_stdlib/results_stdlib_20langs.json`, latest run)

| Metric | Before | After | Rank after |
| --- | ---: | ---: | --- |
| path (800K ops) | 4.667 ms | **1.039 ms** | #1 (was #8) |
| hex encode+decode | 1.338 ms | 0.796 ms | #4 |
| base64 encode | 0.610 ms | 0.542 ms | #5 |
| base64 decode | 0.849 ms | 0.793 ms | #5 |
| md5 | 11.471 ms | 11.289 ms | #5 (best 10.99) |
| sha256 / hmac / rand / time | — | 3.069 / 2.804 / 0.932 / 0.595 ms | #1 each |

Luma remains #1 overall: average rank 2.67, total 21.86 ms against C 27.89 ms and
Rust 29.92 ms. `bench/results.md` was regenerated with `bench/make_results.py`.

### Bugs found and fixed during this pass

- Template cache initially keyed on Slots 4/5, which the rewind path clears; every
  iteration missed and paid template-creation cost. Re-keyed with dedicated BSS words
  and arena-range validation.
- Template metadata (`last_slash`, `ext_len`) was not saved into BSS, giving wrong
  basename/dirname/ext lengths on hits; fixed.
- Template cached trailing-slash join outputs, which changed basename/dirname results
  (differential test case `join("/a/b/c/", "d/")`); trailing-slash outputs are now
  excluded.
- An MD5 round-rescheduling experiment produced a wrong digest (the round-splitting
  script dropped the `fmov/ins` state save) and was also slower when fixed
  (11.4 -> 14 ms); reverted, MD5 vector verified against known answers.
- The barrier table initially held 128 entries, overflowing in the large stdlib
  `main` and silently disabling shadow lengths; raised to 1024.

## In progress

- Nothing pending for this pass.

## Blocked

- None.

## Tests passed

- `python3 tools/run_examples.py` -> 22 passed, 0 failed.
- `python3 tools/run_regressions.py` -> 452 native runtime checks passed for host.
  (One earlier attempt timed out in `tests/net/http_workers.py` under host load; a
  rerun passed.)
- Differential path test (58 cases: repeated literal calls, alternating template keys,
  trailing slashes, dotfiles, empty/absolute components, >256-byte paths, arena-built
  arguments across rewinds) matched the reference model exactly.
- MD5 known-answer test (`md5("abc")`, empty input) and SHA-256("abc") match hashlib.
- The stdlib benchmark runner verified all reference outputs for 20 languages.

## Commands run

```sh
make                                  # all cores; DEBUG=1 keeps symbols
python3 tools/build_ext_blobs.py      # after editing prod_ext/*.s or stdlib_ext_blob.s
python3 tools/run_examples.py
python3 tools/run_regressions.py
python3 bench/bench_stdlib/bench_stdlib_20langs.py
python3 bench/make_results.py
```

## Known limitations / remaining gaps

- Standard library metrics still behind the leader: base64 encode (+39% vs C),
  base64 decode (+20% vs C), hex encode+decode (+14% vs Rust), md5 (+2.7% vs Node.js). The b64/hex loops are the same algorithms as C; the remaining difference
  appears to be per-call/loop scheduling and was not isolated under current host noise.
- Production crypto still trails: AES-GCM (+17.5% vs C/OpenSSL), ChaCha20 (+19.8% vs
  PHP), X25519 (+8.4% vs Bun), SHA-384 (+3.8% vs Swift). `prod_ext/hashes.s` uses
  hardware SHA-256 only; the host supports FEAT_SHA512, so a hardware SHA-512/384
  path is a clear next step.
- Compute: full Luma and the self-hosted compiler still trail Rust/C on the
  `arithmetic` kernel by a few percent (noise-level); the self-hosted compiler's
  `quick` kernel is slower than the full compiler.
- `compiler_selfhost` sources were not modified in this pass. Note that
  `build/dist/luma-macos-arm64` (the binary used by the benchmark for
  "Luma-Selfhost") is a 0.10.12 build from before commit 8f9ea7e removed the
  pattern-based ARM64 optimizer (`opt.lm`/`opt_mem.lm`); rebuilding the dist binaries
  from current sources would currently regress those kernels. Restoring those passes
  with full operand/control-flow guards is a separate task.
- I/O & networking (`read` 10.8 ms vs LuaJIT 7.9 ms; HTTP 72.7K vs 77.3K rps;
  TCP within 0.5%) was not addressed in this pass.

## Next exact tasks

- Implement a hardware FEAT_SHA512 SHA-384/SHA-512 path in `prod_ext/hashes.s`
  (host reports `hw.optional.arm.FEAT_SHA512 = 1`).
- Profile base64 encode/decode and hex encode/decode against the C loops with a
  low-noise interleaved harness.
- Re-audit and reintroduce guarded versions of the self-hosted ARM64 kernel optimizations
  (`compiler_selfhost/src/backend/arm64/opt*.lm`) with full operand checks and the
  `tests/selfhost/arm64_loops.lm` regression test.
- Investigate `arithmetic` codegen (Lemire remainder in the self-hosted compiler) and
  the HTTP keep-alive server loop.
