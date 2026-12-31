# Blood on Linux x86-64

The comparison uses the [Blood v0.0.28 release](https://github.com/anomalyco/blood/releases/tag/v0.0.28)
([source](https://github.com/anomalyco/blood/tree/c3b7430d145ebedb7248e0b92a86780d14c8c211))
with Clang and LLD 23.1.7 on `PATH`. Blood requires glibc 2.27 or newer,
Clang 16 or newer and an x86-64-v3 CPU. The NixOS host used `nix-ld` for
the compiler and the Nix Clang wrapper for linking.

From the Luma repository root, download the compiler into a temporary
directory and check the archive against the release checksum. Keep
`std-store` next to the compiler.

```sh
blood_dir=$(mktemp -d) &&
(
    archive=blood-0.0.28-linux-x86_64.tar.gz
    cd "$blood_dir" &&
    curl -fsSLO "https://github.com/anomalyco/blood/releases/download/v0.0.28/$archive" &&
    echo "6722f48ec0407017595c0539682077132385607710f1657e3766884a6483365b  $archive" | sha256sum -c - &&
    tar -xzf "$archive"
) && export PATH="$blood_dir:$PATH"
blood --version
clang --version
ld.lld --version
```

Pass `--blood blood` to the [runner](run.py) to include
[the Blood program](workloads.blood) with [its manifest](package.blood).
To check that build independently, run these commands in the same shell.

```sh
(
    set -eu
    cd bench/compare/calx
    blood check
    blood lint
    blood build --release --opt 3 -o "$blood_dir/workloads"
    "$blood_dir/workloads" gcd 173       # 4115721
    "$blood_dir/workloads" search 173    # 4630594150
)
```

The build uses Blood's [default overflow checks and x86-64-v3 target](https://github.com/anomalyco/blood/blob/v0.0.28/docs/guide/perf.md).
The program uses checked indexing, signed 64-bit totals and unsigned 64-bit
array indices. Its executable links glibc dynamically, so the file size
excludes that shared library. The reported build used `ld.lld` on `PATH`.
Changing linkers can affect executable size.
