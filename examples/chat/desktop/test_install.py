"""Stage the desktop files and launch each installed binary's own GTK tests."""

import configparser
import os
from pathlib import Path
import shlex
import shutil
import socket
import subprocess
import tempfile


def installed_command(root, app, expected):
    launcher = root / "share" / "applications" / f"org.luma_lang.{app}.desktop"
    if shutil.which("desktop-file-validate"):
        subprocess.run(["desktop-file-validate", launcher], check=True)
    config = configparser.ConfigParser(interpolation=None)
    config.read(launcher, encoding="utf-8")
    entry = config["Desktop Entry"]
    assert shlex.split(entry["Exec"]) == expected
    assert entry["TryExec"] == expected[0]
    assert entry["Terminal"] == "false"
    assert (launcher.stat().st_mode & 0o777) == 0o644
    command = root / "bin" / expected[0]
    assert (command.stat().st_mode & 0o777) == 0o755
    assert Path(shutil.which(expected[0], path=str(root / "bin"))) == command
    return command


def test_install():
    source = Path(__file__).resolve().parents[1]
    with tempfile.TemporaryDirectory(prefix="luma staging ") as directory:
        root = Path(directory) / "usr"
        subprocess.run(["make", "install", "install-live", "PREFIX=/usr", f"DESTDIR={directory}"],
                       cwd=source, check=True)
        demo = installed_command(root, "ChatDemo", ["luma-chat"])
        live = installed_command(root, "Chat", ["luma-chat-live", "client", "9141"])
        # Run away from the checkout to catch dependencies on source files.
        env = dict(os.environ, G_DEBUG="fatal-criticals")
        subprocess.run([demo, "--self-test"], cwd=root, env=env, timeout=15, check=True)
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = str(sock.getsockname()[1])
        subprocess.run([live, "test", port, "--db", "test room.db"], cwd=root,
                       env=env, timeout=30, check=True)
        print("PASS staged chat launchers and installed GTK binaries")


if __name__ == "__main__":
    test_install()
