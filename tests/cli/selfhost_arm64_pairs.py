"""Run every tests/run pair in debug and release on Linux ARM64."""

import argparse
from collections import defaultdict
from pathlib import Path
import platform
import re
import subprocess
import tempfile

RUN = Path(__file__).resolve().parents[1] / "run"

# Pin successes by name so a newly supported program cannot hide a regression.
# Add newly passing fixtures here after verifying both profiles.
REQUIRED = frozenset("""
addr_of affine_range arrays ascii_case binrec binrec_base borrowed_containers bounded_mod
byte_store checked_loops contextual_names divmod_pair early_continue enums_switch
expression_calls float_struct floats frame_copy frame_operands functional generics
guard_assignment guard_chains ifconv ifconv2 imports index_updates inline_alias
inplace_ops int_types int_widening json_full large_fixed_arrays leaf_three_slices
loop_literal_cases loop_ranges loop_sink loops map_set_str mask_width math math_full
memory_intrinsics mul_bound mul_const_range mut_struct_fields nested_result nested_structs
net_strings opt_edge_cases optional_length optionals_result packed_sum par_deep_stack
par_leaf_regs par_mod_reduce par_nested par_stress radix_sort rand_reduction range_facts
range_folds reduction_order regex_full register_pressure remainder_loop shift_assign
shift_guard short_circuit signed_constants signed_division slice_fold slice_range_guards
socket_wait sort str_length_fold str_range_copy str_range_equal str_reclaim
string_lifetime string_mutation string_records string_scan strings_mut_struct
struct_methods structs tail_calls template_strings trial_division ts_builtins u64_u8_ops
unsigned_math vec_append vec_opt_agg vec_sb vec_slice_args vec_sum
""".split())


def run_pair(compiler, runner, work, source, expected, flags):
    binary = work / "program"
    binary.unlink(missing_ok=True)
    build = subprocess.run([*compiler, "build", *flags, "--target", "linux-arm64", source, "-o", binary],
                           cwd=work, stdin=subprocess.DEVNULL, capture_output=True, timeout=20)
    if build.returncode:
        log = (build.stdout + build.stderr).decode(errors="replace")
        diagnostic = re.search(r"^error\[E\d+\]: (.+)$", log, re.M)
        if build.returncode == 1 and diagnostic and not binary.exists():
            return diagnostic.group(0)
        raise AssertionError(f"compiler exited {build.returncode} {log[:400]}")

    result = subprocess.run([*runner, binary], cwd=work, stdin=subprocess.DEVNULL,
                            capture_output=True, timeout=10)
    if result.returncode or result.stdout != expected:
        raise AssertionError(f"exit {result.returncode}, stdout {result.stdout[:200]!r}, "
                             f"expected {expected[:200]!r}, stderr {result.stderr[:200]!r}")
    return None


def check(compiler, runner, work):
    fixtures = {p.stem: p for p in sorted(RUN.glob("*.out"))}
    failures = [f"{name} missing expected output" for name in sorted(REQUIRED - fixtures.keys())]
    unsupported = defaultdict(list)
    passed = set()
    for name, output in fixtures.items():
        source = output.with_suffix(".lm")
        if not source.is_file():
            failures.append(f"{name} missing source")
            continue
        expected = output.read_bytes()
        rejected = {}
        for profile, flags in (("debug", []), ("release", ["--release"])):
            try:
                reason = run_pair(compiler, runner, work, source, expected, flags)
            except (AssertionError, subprocess.TimeoutExpired) as exc:
                failures.append(f"{name} {profile} {exc}")
                break
            if reason:
                rejected[profile] = reason
        else:
            if not rejected:
                passed.add(name)
            elif name in REQUIRED or len(rejected) != 2:
                failures.append(f"{name} " + ", ".join(f"{p} {why}" for p, why in rejected.items()))
            else:
                unsupported[" / ".join(dict.fromkeys(rejected.values()))].append(name)

    print(f"Linux ARM64 matched {len(passed)}/{len(fixtures)} pairs in both debug and release")
    if passed - REQUIRED:
        print("Newly supported", ", ".join(sorted(passed - REQUIRED)))
    for reason, names in sorted(unsupported.items()):
        print(f"Unsupported ({len(names)}) {reason} — {', '.join(names)}")
    if failures:
        raise SystemExit("\n".join(f"FAIL {failure}" for failure in failures))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    parser.add_argument("--compiler-runner", help="emulator for the compiler itself")
    native = platform.system() == "Linux" and platform.machine().lower() in ("aarch64", "arm64")
    parser.add_argument("--qemu", default=None if native else "qemu-aarch64",
                        help="emulator for generated Linux ARM64 programs")
    args = parser.parse_args()
    command = [args.compiler.resolve()]
    if args.compiler_runner:
        command.insert(0, args.compiler_runner)
    with tempfile.TemporaryDirectory() as tmp:
        check(command, [args.qemu] if args.qemu else [], Path(tmp))
