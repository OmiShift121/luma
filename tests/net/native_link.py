"""Link hosted Linux socket calls into an executable that also calls C."""

from pathlib import Path
import subprocess
import sys
import tempfile


def main():
    luma = Path(sys.argv[1]).resolve()
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)

        def run(*args):
            return subprocess.check_output(args, cwd=root, text=True, timeout=15)

        # Let the kernel pick the port and query it through the C ABI.
        (root / "port.c").write_text("""
#include <stdint.h>
#include <netinet/in.h>
#include <sys/socket.h>
int64_t listener_port(int64_t fd) {
    struct sockaddr_in addr = {0};
    socklen_t size = sizeof(addr);
    if (getsockname(fd, (struct sockaddr *)&addr, &size)) return -1;
    return ntohs(addr.sin_port);
}
""")
        run("cc", "-c", "port.c")
        (root / "app.lm").write_text('''
import * as net from "net";
extern "C" function listener_port(fd: i64): i64;
function main() {
    const server = net.tcpListen("127.0.0.1", 0);
    assert(server >= 0);
    let port = 0;
    unsafe { port = listener_port(server); }
    assert(port > 0);
    const client = net.tcpConnect("127.0.0.1", port);
    assert(client >= 0);
    assert(net.waitReadable(server, 2000) > 0);
    const peer = net.tcpAccept(server);
    assert(peer >= 0);
    assert(net.send(client, "X") == 1);
    let buf: u8[1] = [0];
    assert(net.recvBytes(peer, buf) == 1 && buf[0] == 88);
    assert(net.sendBytes(peer, buf, 1) == 1);
    assert(net.recv(client, 1) == "X");
    net.close(client);
    net.close(peer);
    net.close(server);
    println("ok");
}
''')
        for mode in ([], ["--release"]):
            run(luma, "build", "app.lm", *mode, "--link", "port.o", "-o", "linked")
            assert run("./linked") == "ok\n"
            run(luma, "build", "app.lm", *mode, "--obj", "-o", "app.o")
            run("cc", "app.o", "port.o", "-o", "hosted")
            assert run("./hosted") == "ok\n"

        # Native dependencies in a project use the same hosted object backend.
        run(luma, "new", "demo")
        with (root / "demo/luma.toml").open("a") as manifest:
            manifest.write('\n[dependencies.native]\nlibs = ["m"]\n')
        (root / "demo/src/main.lm").write_text('''
import * as net from "net";
const fd = net.udpBind("127.0.0.1", 0);
assert(fd >= 0);
net.close(fd);
println("ok");
''')
        root = root / "demo"
        assert run(luma, "run") == "ok\n"


if __name__ == "__main__":
    main()
