"""Check that luma build preserves its inputs, including output aliases."""

import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile


def run(luma):
    compiler = str(Path(luma).resolve())
    default = "a.exe" if os.name == "nt" else "a.out"
    failures = []

    def check(output, *flags, project=False, imported=False, link=None, implicit=False, replace=False):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            main = root / ("src/main.lm" if project else "main.lm")
            inputs = {main: b'function main() { println(42); }\n'}
            if project:
                main.parent.mkdir()
                inputs[root / "luma.toml"] = b'[package]\nname = "demo"\n'
            if imported:
                inputs[main] = b'import { answer } from "./helper";\nprintln(answer());\n'
                inputs[root / output] = b'export function answer(): i64 { return 42; }\n'
            for path, data in inputs.items():
                path.write_bytes(data)

            out = root / output
            if link:
                try:
                    link(main, out)
                except (NotImplementedError, OSError) as error:
                    print(f"SKIP {output}: {error}")
                    return
                inputs[out] = inputs[main]
            old_binary = b"\x00\xffold binary"
            if replace:
                out.write_bytes(old_binary)

            args = ["build", *flags]
            if not project:
                args.append(main.name)
            if not implicit:
                args.extend(["-o", output])
            result = subprocess.run([compiler, *args], cwd=root, stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT, timeout=15)
            log = result.stdout.decode(errors="replace").replace("\\", "/")
            changed = [str(p.relative_to(root)) for p, data in inputs.items()
                       if not p.is_file() or p.read_bytes() != data]
            if replace:
                ok = (result.returncode == 0 and out.is_file()
                      and out.read_bytes() not in (b"", old_binary))
            else:
                ok = result.returncode == 1 and "overwrite" in log.lower() and output in log
            if changed or not ok:
                failures.append(f"{' '.join(args)}: exit {result.returncode}, changed {changed}\n{log}")

    check("main.lm")
    check("./main.lm")
    check("helper.lm", imported=True)
    check("hardlink", link=os.link)
    check("symlink", link=os.symlink)
    check("luma.toml", project=True)
    check("src/main.lm", project=True)
    check("main.lm", "--obj")
    check(default, link=os.link, implicit=True)
    check("a.exe", "--target", "windows-x86_64", link=os.link, implicit=True)
    if sys.platform == "linux" and platform.machine() in ("x86_64", "amd64") and shutil.which("cc"):
        check("main.lm", "-lm")
    check(default, replace=True)
    if failures:
        raise AssertionError("\n".join(failures))


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(f"usage: {sys.argv[0]} LUMA")
    run(sys.argv[1])
