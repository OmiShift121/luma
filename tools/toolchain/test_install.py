"""Exercise the installer without a network connection or native toolchain."""

import ctypes
from hashlib import sha256
from io import BytesIO, StringIO
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import install


class ReleaseChecksums(unittest.TestCase):
    def test_hosts(self):
        hosts = {
            "linux-arm32", "linux-arm64", "linux-x86", "linux-x86_64",
            "linux-riscv32", "linux-riscv64", "macos-arm64", "macos-x86_64",
            "windows-arm32", "windows-arm64", "windows-x86", "windows-x86_64",
        }
        self.assertEqual(set(install.assets("0.10.11")), hosts)

    def test_native_hosts(self):
        cases = [
            ("Linux", "x86_64", "linux-x86_64"), ("Linux", "i686", "linux-x86"),
            ("Linux", "aarch64", "linux-arm64"), ("Linux", "armv7l", "linux-arm32"),
            ("Linux", "riscv32", "linux-riscv32"), ("Linux", "riscv64", "linux-riscv64"),
            ("Windows", "AMD64", "windows-x86_64"), ("Windows", "x86", "windows-x86"),
            ("Windows", "ARM64", "windows-arm64"), ("Windows", "ARM", "windows-arm32"),
            ("Darwin", "arm64", "macos-arm64"), ("Darwin", "x86_64", "macos-x86_64"),
            ("Linux", "amd64", "linux-x86_64"), ("Linux", "armv8l", "linux-arm32"),
            ("Windows", "i386", "windows-x86"), ("Windows", "aarch64", "windows-arm64"),
        ]
        with patch.dict(os.environ, {}, clear=True), patch("sys.byteorder", "little"), \
                patch("ctypes.WinDLL", create=True, side_effect=AttributeError), \
                patch("subprocess.check_output", return_value=b""):
            for system, machine, expected in cases:
                with self.subTest(system=system, machine=machine), \
                        patch("platform.system", return_value=system), \
                        patch("platform.machine", return_value=machine):
                    self.assertEqual(install.native_host(), expected)

    def test_windows_native_machine(self):
        with patch("platform.system", return_value="Windows"), \
                patch("platform.machine", return_value="AMD64"), \
                patch.dict(os.environ, {}, clear=True), \
                patch("ctypes.WinDLL", create=True) as dll:
            def query(handle, process, native):
                ctypes.cast(process, ctypes.POINTER(ctypes.c_ushort))[0] = 0x8664
                ctypes.cast(native, ctypes.POINTER(ctypes.c_ushort))[0] = machine
                return 1

            dll.return_value.IsWow64Process2.side_effect = query
            for machine, expected in [(0xAA64, "windows-arm64"), (0x8664, "windows-x86_64"),
                                      (0x014C, "windows-x86"), (0x01C4, "windows-arm32")]:
                self.assertEqual(install.native_host(), expected)
            machine = 0xFFFF
            with self.assertRaisesRegex(ValueError, "--list"):
                install.native_host()

    def test_windows_fallback(self):
        with patch("platform.system", return_value="Windows"), \
                patch("platform.machine", return_value="x86"), \
                patch.dict(os.environ, PROCESSOR_ARCHITEW6432="ARM64"), \
                patch("ctypes.WinDLL", create=True) as dll:
            dll.return_value.IsWow64Process2.side_effect = [0, OSError(), AttributeError()]
            for _ in range(3):
                self.assertEqual(install.native_host(), "windows-arm64")

    def test_darwin_probe_fallback(self):
        for replies, expected in [([b"0", b"0"], "macos-x86_64"), ([b"", b"0"], "macos-x86_64"),
                                  ([b"0", b"1"], "macos-arm64"),
                                  ([OSError(), b"1"], "macos-arm64")]:
            with patch("subprocess.check_output", side_effect=replies):
                self.assertEqual(install.darwin_x64_host(), expected)


class InstallerTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.out = self.root / "new install"
        self.version = "1.2.3"
        self.blob = b"fake compiler\x00"
        self.digest = sha256(self.blob).hexdigest()
        self.manifest = self.root / "1.2.3.sha256"
        self.manifest.write_text(
            f"{self.digest}  luma-linux-x86_64\n{self.digest}  luma-windows-arm64.exe\n")
        here = patch.object(install, "HERE", self.root)
        here.start()
        self.addCleanup(here.stop)
        network = patch("urllib.request.urlopen", side_effect=AssertionError("unexpected download"))
        self.open = network.start()
        self.addCleanup(network.stop)

    def cli(self, *args, status=0):
        with patch("sys.argv", ["install.py", self.version, *map(str, args)]), \
                patch("sys.stdout", new_callable=StringIO) as out, \
                patch("sys.stderr", new_callable=StringIO) as err:
            try:
                install.main()
                code = 0
            except SystemExit as exc:
                code = exc.code
            self.assertEqual(code, status, err.getvalue())
            return out.getvalue(), err.getvalue()

    def test_native_offline(self):
        self.manifest.write_text(f"{self.digest}  luma-macos-arm64\n")
        (self.root / "luma-macos-arm64").write_bytes(self.blob)
        with patch("platform.system", return_value="Darwin"), \
                patch("platform.machine", return_value="x86_64"):
            for args, replies in [((), [b"1\n"]), (("native",), [b"", b"1\n"])]:
                with patch("subprocess.check_output", side_effect=replies) as probe:
                    out, err = self.cli(*args, "--offline", self.root, "--into", self.out)
                    self.assertEqual([c.args[0][-1] for c in probe.call_args_list],
                                     ["sysctl.proc_translated", "hw.optional.arm64"][:len(replies)])
                binary = self.out / "luma"
                self.assertEqual(out.strip(), str(binary))
                self.assertEqual(binary.read_bytes(), self.blob)
                for term in ("macos-arm64", "self-hosted", "macos-x86_64", "Rosetta"):
                    self.assertIn(term, err)
                binary.unlink()

    def test_explicit_and_list_skip_detection(self):
        (self.root / "luma-windows-arm64.exe").write_bytes(self.blob)
        with patch("platform.system", side_effect=AssertionError("unexpected detection")):
            self.assertEqual(self.cli("--list"), ("linux-x86_64\nwindows-arm64\n", ""))
            out, err = self.cli("windows-arm64", "--offline", self.root, "--into", self.out)
            self.assertEqual((out.strip(), err), (str(self.out / "luma.exe"), ""))

    def test_inconclusive_mac_stops_before_download(self):
        self.manifest.write_text(f"{self.digest}  luma-macos-x86_64\n")
        with patch("platform.system", return_value="Darwin"), \
                patch("platform.machine", return_value="x86_64"):
            for replies in ([b"0", OSError()], [subprocess.TimeoutExpired("sysctl", 3), b""],
                            [b"unexpected", b"0"], [b"", b"2"]):
                with self.subTest(replies=replies), patch("subprocess.check_output", side_effect=replies):
                    _, err = self.cli("--into", self.out, status=1)
                    self.assertIn("--list", err)
        self.open.assert_not_called()
        self.assertFalse(self.out.exists())

    def test_native_requires_pinned_asset(self):
        with patch.object(install, "native_host", return_value="linux-arm64"):
            _, err = self.cli("--into", self.out, status=1)
            self.assertIn("no linux-arm64 compiler for Luma 1.2.3", err)
        self.open.assert_not_called()
        self.assertFalse(self.out.exists())

    def test_native_verification_and_no_overwrite(self):
        source = self.root / "luma-linux-x86_64"
        args = ("--offline", self.root, "--into", self.out)
        with patch.object(install, "native_host", return_value="linux-x86_64"):
            source.write_bytes(b"corrupt")
            self.assertIn("SHA-256", self.cli(*args, status=1)[1])
            self.assertFalse(self.out.exists())
            source.write_bytes(self.blob)
            self.assertEqual(self.cli(*args), (str(self.out / "luma") + "\n", ""))
            self.assertIn("already exists", self.cli(*args, status=1)[1])

    def test_unknown_host_stops_before_download(self):
        for system, machine, endian in [
                ("Linux", "arm", "little"), ("Linux", "armv7b", "little"),
                ("Linux", "riscv64", "big"), ("Windows", "riscv64", "little"),
                ("Darwin", "i386", "little"), ("FreeBSD", "amd64", "little"),
                ("Darwin", "x86_64", "little")]:
            with self.subTest(system=system, machine=machine), \
                    patch("platform.system", return_value=system), \
                    patch("platform.machine", return_value=machine), \
                    patch.dict(os.environ, {}, clear=True), patch("sys.byteorder", endian), \
                    patch("ctypes.WinDLL", create=True, side_effect=OSError), \
                    patch("subprocess.check_output", side_effect=OSError()):
                _, err = self.cli("--into", self.out, status=1)
                self.assertIn("--list", err)
        self.open.assert_not_called()
        self.assertFalse(self.out.exists())

    def test_release(self):
        self.assertEqual(list(install.assets(self.version)), ["linux-x86_64", "windows-arm64"])
        self.open.side_effect = None
        self.open.return_value = BytesIO(self.blob)
        path = install.install(self.version, "linux-x86_64", self.out)
        self.open.assert_called_once_with(
            "https://github.com/luma-lang/luma/releases/download/v1.2.3/luma-linux-x86_64",
            timeout=30)
        self.assertEqual(path.name, "luma")
        self.assertEqual(path.read_bytes(), self.blob)
        if os.name == "posix":
            self.assertTrue(os.access(path, os.X_OK))
        with self.assertRaises(FileExistsError):
            install.install(self.version, "linux-x86_64", self.out)
        self.assertEqual(self.open.call_count, 1)

    def test_offline(self):
        source = self.root / "luma-windows-arm64.exe"
        for data in (None, b"", self.blob[:-1], self.blob + b"!"):
            if data is not None:
                source.write_bytes(data)
            with self.assertRaises((FileNotFoundError, ValueError)):
                install.install(self.version, "windows-arm64", self.out, self.root)
            self.assertFalse(self.out.exists())
        source.write_bytes(self.blob)
        path = install.install(self.version, "windows-arm64", self.out, self.root)
        self.assertEqual(path.name, "luma.exe")
        self.assertEqual(path.read_bytes(), self.blob)

    def test_invalid_input(self):
        for version, target in (("../1.2.3", "linux-x86_64"), ("1.2.3", "../foo"),
                                ("0.0.0", "linux-x86_64")):
            with self.assertRaises(ValueError):
                install.install(version, target, self.out)
        for line in ("", "bad", f"{self.digest}  luma-linux-x86_64.exe",
                     f"{self.digest}  luma-../bad", self.manifest.read_text() * 2):
            self.manifest.write_text(line)
            with self.assertRaises(ValueError):
                install.assets(self.version)

    def test_bad_download(self):
        self.open.side_effect = None
        self.open.return_value = BytesIO(self.blob[:-1])
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            install.install(self.version, "linux-x86_64", self.out)
        self.assertFalse(self.out.exists())

    def test_concurrent_installation(self):
        def other_writer(*args, **kwargs):
            self.out.mkdir()
            (self.out / "luma").write_bytes(b"other")
            return BytesIO(self.blob)

        self.open.side_effect = other_writer
        with self.assertRaises(FileExistsError):
            install.install(self.version, "linux-x86_64", self.out)
        self.assertEqual([p.name for p in self.out.iterdir()], ["luma"])
        self.assertEqual((self.out / "luma").read_bytes(), b"other")


if __name__ == "__main__":
    unittest.main()
