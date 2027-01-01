"""Exercise the installer without a network connection or native toolchain."""

from hashlib import sha256
from io import BytesIO
import os
from pathlib import Path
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
        for version in ("0.10.11", "0.10.12", "0.11.0", "0.12.0"):
            with self.subTest(version=version):
                self.assertEqual(set(install.assets(version)), hosts)

    def test_intel_mac_asset(self):
        name, _ = install.assets("0.11.0")["macos-x86_64"]
        self.assertEqual(name, "luma-macos-intel")
        self.assertEqual(install.assets("0.10.12")["macos-x86_64"][0], "luma-macos-x86_64")
        self.assertEqual(install.assets("0.12.0")["macos-x86_64"][0], "luma-macos-x86_64")


class InstallerTests(unittest.TestCase):
    def test_reject_mislabeled_intel_asset(self):
        (self.root / "0.11.0.sha256").write_text(f"{self.digest}  luma-macos-x86_64\n")
        with self.assertRaisesRegex(ValueError, "corrected"):
            install.assets("0.11.0")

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
