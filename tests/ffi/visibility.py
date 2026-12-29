"""Native libraries must not call a Luma module export in place of libc."""

from pathlib import Path
import subprocess
import sys
import tempfile

LUMA = Path(sys.argv[1]).resolve()


def run(*args):
    return subprocess.check_output(args, cwd=root, text=True, timeout=15)


def globals_in(path):
    rows = run("nm", "-g", "--defined-only", path).splitlines()
    return {row.split()[-1] for row in rows}


with tempfile.TemporaryDirectory() as folder:
    root = Path(folder)
    (root / "peer.lm").write_text('''
export function close(fd: i64): i64 { return fd + 43; }
export "C" function peerApi(): i64 { return close(-1); }
''')
    (root / "app.lm").write_text('''
import { close } from "./peer";
extern "C" function checkClose(): i64;
export function appHelper(): i64 { return close(-1); }
export "C" function appApi(): i64 { return appHelper(); }
function main() {
    println(appApi());
    unsafe { println(checkClose()); }
}
''')
    (root / "probe.c").write_text('''
#include <errno.h>
#include <stdint.h>
#include <unistd.h>
int64_t checkClose(void) {
    errno = 0;
    return close(-1) == -1 && errno == EBADF;
}
''')
    run("cc", "-fPIC", "-c", "probe.c")
    for flags in ([], ["--release"]):
        run(LUMA, "build", *flags, "app.lm", "--link", "probe.o", "-o", "app")
        assert run("./app") == "42\n1\n"
        for artifact, mode in (("app", []), ("app.so", ["--lib"]), ("app.o", ["--obj"])):
            if mode:
                link = [] if artifact == "app.o" else ["--link", "probe.o"]
                run(LUMA, "build", *flags, *mode, "app.lm", *link, "-o", artifact)
            names = globals_in(artifact)
            assert {"main", "appApi", "peerApi"} <= names, names
            assert "close" not in names, names
            assert ("appHelper" in names) == (artifact == "app.o"), names
        run("cc", "app.o", "probe.o", "-o", "manual")
        assert run("./manual") == "42\n1\n"
    run(LUMA, "build", "--target", "linux-kernel", "peer.lm", "-o", "kernel.o")
    assert {"close", "peerApi"} <= globals_in("kernel.o")
