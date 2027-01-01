#!/usr/bin/env python3
"""Recursive functions whose base case can return before the prologue.

Usage: entry_guard.py COMPILER [TARGET [RUNNER...]]
Builds one function for every comparison, shape, operand and type, and compares
the results with the same rules computed here.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

OPS = {"<": lambda a, b: a < b, "<=": lambda a, b: a <= b, ">": lambda a, b: a > b,
       ">=": lambda a, b: a >= b, "==": lambda a, b: a == b, "!=": lambda a, b: a != b}
I64 = [-(2**63) + 9, -129, -1, 0, 5, 127, 128, 2**63 - 9]
U64 = [0, 4, 5, 6, 2**63 - 9, 2**63, 2**64 - 9]


def main():
    compiler, target, *runner = sys.argv[1:] + ([""] if len(sys.argv) == 2 else [])
    source, calls, want = [], [], []
    n = 0
    # With and without a slice in front, which moves the other arguments by two registers.
    for kind, values, lead in (("i64", I64, 1), ("u64", U64, 1), ("i64", I64, 0), ("u64", U64, 0)):
        first, given = ("s: readonly i64[], ", "s, ") if lead else ("", "")
        for op, rule in OPS.items():
            # The last call either stays a call or becomes a jump, which has its own test.
            for shape, tail in (("return first", 0), ("return last", 0), ("return first", 1), ("return last", 1)):
                for left, right, result in (("a", "5", "a"), ("a", "5", "7"), ("a", "5", "c"), ("a", "b", "7"), ("b", "a", "b"), ("c", "127", "a"), ("c", "b", "c")):
                    head = f"function f{n}({first}a: {kind}, b: {kind}, c: {kind}, d: i64): {kind} {{"
                    again = f"if (d == 0) {{ return 99; }} const r = f{n}({given}b, c, a, d - 1); if (r == 99) {{ return 98; }} return r;"
                    if tail:
                        again = f"if (d == 0) {{ return 99; }} return f{n}({given}b, c, a, d - 1);"
                    test = f"{left} {op} {right}"
                    if shape == "return first":
                        source.append(f"{head} if ({test}) {{ return {result}; }} {again} }}")
                    else:
                        source.append(f"{head} if ({test}) {{ {again} }} return {result}; }}")

                    def run(a, b, c, d):
                        value = lambda x: {"a": a, "b": b, "c": c}.get(x) if x in "abc" else int(x)
                        if rule(value(left), value(right)) == (shape == "return first"):
                            return value(result)
                        if d == 0:
                            return 99
                        r = run(b, c, a, d - 1)
                        return 98 if r == 99 and not tail else r

                    for i in range(len(values)):
                        a, b, c = values[i], values[(i * 3 + 1) % len(values)], values[(i * 5 + 2) % len(values)]
                        calls.append(f"println(f{n}({given}v{kind}[{i}], v{kind}[{(i * 3 + 1) % len(values)}], v{kind}[{(i * 5 + 2) % len(values)}], 2));")
                        want.append(str(run(a, b, c, 2)))
                    n += 1
    show = lambda v: f"(0 - {-v})" if v < 0 else str(v)
    groups = [calls[i:i + 100] for i in range(0, len(calls), 100)]
    text = "\n".join(source) + "\n"
    for i, group in enumerate(groups):
        text += f"function group{i}(s: readonly i64[], vi64: readonly i64[], vu64: readonly u64[]) {{\n" + "\n".join(group) + "\n}\n"
    text += f"function main() {{\n let s: i64[1] = [0];\n let vi: i64[{len(I64)}] = [{', '.join(map(show, I64))}];\n let vu: u64[{len(U64)}] = [{', '.join(map(show, U64))}];\n"
    text += "".join(f" group{i}(s, vi, vu);\n" for i in range(len(groups))) + "}\n"
    with tempfile.TemporaryDirectory(prefix="luma-guard-") as d:
        src, out = Path(d, "t.lm"), Path(d, "t")
        src.write_text(text)
        cmd = [compiler, "build", str(src), "-o", str(out)] + (["--target", target] if target else [])
        r = subprocess.run(cmd, capture_output=True, text=True)
        if r.returncode:
            sys.exit(f"entry_guard: does not compile\n{(r.stdout + r.stderr)[:1500]}")
        got = subprocess.run([*runner, str(out)], capture_output=True, text=True, timeout=50)
        lines = got.stdout.split()
        wrong = [(i, x, y) for i, (x, y) in enumerate(zip(lines, want)) if x != y]
        if got.returncode or len(lines) != len(want) or wrong:
            sys.exit(f"entry_guard: FAIL exit={got.returncode} {len(lines)}/{len(want)} lines, {len(wrong)} wrong: {wrong[:4]}\n"
                     + "".join(f"{calls[i]}  {source[int(calls[i].split('(')[1][1:])]}\n" for i, *_ in wrong[:4]))
    print(f"entry_guard: PASS ({len(want)} results)")


if __name__ == "__main__":
    main()
