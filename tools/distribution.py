"""Build source and license downloads from the exact compiler revision."""
import hashlib
from pathlib import Path
import subprocess
import sys
import tarfile
import zipfile


NOTICES = ("LICENSE", "LICENSES/MIT.txt", "LICENSES/GPL-2.0-only.txt",
           "NOTICE", "AUTHORS.md", "ADDITIONAL_TERMS.md", "TRADEMARK.md",
           "docs/licensing.md")
# The GNU texts are verbatim downloads. The MIT text is the pre-migration LICENSE.
DIGESTS = {
    "LICENSE": "3972dc9744f6499f0f9b2dbf76696f2ae7ad8af9b23dde66d6af86c9dfb36986",
    "LICENSES/MIT.txt": "efc1123cb510df152b6f241fffe300ea9563243b13aaebbe94a4d6a8b870fafb",
    "LICENSES/GPL-2.0-only.txt": "edaef632cbb643e4e7a221717a6c441a4c1a7c918e6e4d56debc3d8739b233f6",
}


def check_archive(source, expected):
    with tarfile.open(source, "r:gz") as archive:
        contents = {p.name for p in archive if not p.isdir()}
        if contents != {"luma/" + path for path in expected}:
            raise SystemExit("Source archive must contain the complete tracked tree")

        def read(name):
            return archive.extractfile("luma/" + name).read()

        notices = {path: read(path) for path in NOTICES}
        for path, digest in DIGESTS.items():
            if hashlib.sha256(notices[path]).hexdigest() != digest:
                raise SystemExit(f"Check the original license text in {path}")
        if read("std/LICENSE") != notices["LICENSES/MIT.txt"]:
            raise SystemExit("The standard library must retain the original MIT notice")
        for path in NOTICES:
            if not notices[path].strip() or notices[path] != Path(path).read_bytes():
                raise SystemExit(f"Missing or mismatched notice in {path}")
        for path in ("compiler/entry/main.s", "compiler_selfhost/src/main.lm"):
            if b"SPDX-License-Identifier: GPL-3.0-or-later" not in read(path).splitlines()[0]:
                raise SystemExit(f"Check the compiler license in {path}")
        for name in ("adapter.c", "init.c"):
            path = "examples/linux_component/" + name
            if not read(path).startswith(b"// SPDX-License-Identifier: GPL-2.0\n"):
                raise SystemExit(f"Check the Linux example license in {path}")
        if b'license = "GPL-3.0-or-later"' not in read("compiler_selfhost/luma.toml"):
            raise SystemExit("Check the compiler package license")
        return notices


def package(out, revision):
    subprocess.run(["git", "diff", "--quiet", revision, "--"], check=True)
    out.mkdir(parents=True, exist_ok=True)
    source = out / f"source-{revision}.tar.gz"
    subprocess.run(["git", "archive", "--format=tar.gz", "--prefix=luma/",
                    "-o", str(source), revision], check=True)
    tracked = subprocess.check_output(["git", "ls-tree", "-rz", "--name-only", revision])
    notices = check_archive(source, tracked.decode().split("\0")[:-1])
    with zipfile.ZipFile(out / "licenses.zip", "w", zipfile.ZIP_DEFLATED) as bundle:
        for name, data in notices.items():
            bundle.writestr(name, data)
    print(f"Verified notices and corresponding source for {revision}")


if __name__ == "__main__":
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    package(Path(sys.argv[1]), head)
