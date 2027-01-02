#!/usr/bin/env python3
"""A program can have more than 255 source files: same-named private functions, struct methods,
generics and trap messages must stay with their own file. Usage: many_files.py LUMA"""
import os, subprocess, sys, tempfile

LUMA = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "build/luma")
COUNT, LIMIT = 600, 16384


def run(*cmd, cwd):
    p = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, timeout=120)
    return p.returncode, p.stdout + p.stderr


def write(d, name, text):
    with open(os.path.join(d, name), "w") as f:
        f.write(text)


def main():
    with tempfile.TemporaryDirectory() as d:
        for i in range(COUNT):
            s = f"struct P{i} {{\n    v: i64;\n    function get(self): i64 {{ return self.v + {i}; }}\n}}\n" if i % 20 == 7 else ""
            use = f"let p = P{i} {{ v: n }}; return helper(n) + pick(n) + p.get() - n - {i};" if s else "return helper(n) + pick(n);"
            write(d, f"m{i}.lm", s + f"function helper(n: i64): i64 {{ return n + {i}; }}\n"
                  f"function pick<T>(v: T): T {{ return v; }}\n"
                  f"export function f{i}(n: i64): i64 {{ {use} }}\n"
                  f"export function d{i}(n: i64): i64 {{ return 100 / n; }}\n")
        write(d, "main.lm", "".join(f'import {{ f{i}, d{i} }} from "./m{i}.lm";\n' for i in range(COUNT)) +
              "function main() {\n    let bad = 0;\n" +
              "".join(f"    if (f{i}(5) != {i + 10}) {{ bad = bad + 1; println({i}); }}\n" for i in range(COUNT)) +
              "    println(bad);\n    println(d513(bad));\n}\n")
        for mode in ([], ["--release"]):
            code, out = run(LUMA, "build", "main.lm", "-o", "prog", *mode, cwd=d)
            assert code == 0, out[:600]
            code, out = run("./prog", cwd=d)
            assert code == 101 and out.startswith("0\n"), (mode, code, out[:400])
            assert "m513.lm" in out or mode, out[:400]
        for i in range(COUNT, LIMIT):
            write(d, f"m{i}.lm", "")
        write(d, "main.lm", "".join(f'import {{ a }} from "./m{i}.lm";\n' for i in range(LIMIT)) + "function main() {}\n")
        code, out = run(LUMA, "check", "main.lm", cwd=d)
        assert code == 1 and "too many source files in one program (the limit is 16384)" in out, out[-600:]
    print("PASS many files")


main()
