#!/usr/bin/env bash
# On Linux x86-64, run the ARM64 compiler and exercise both embedded x86 runtimes.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
# The Makefile generates host-specific includes under build/gen.
cp -R "$root"/{Makefile,VERSION,compiler,tools} "$tmp/"
cd "$tmp"
make -j4 HOST_ARCH=aarch64 AS="clang -c --target=aarch64-linux-gnu" LD=ld.lld
compiler=(qemu-aarch64 ./build/luma)
printf 'sample file' > sample
cat > read.lm <<'LM'
import * as fs from "fs";
function main() {
    try { println(fs.readFile("sample")?); } catch (e) { println(e); }
}
LM
cat > write.lm <<'LM'
import * as fs from "fs";
function main() {
    switch (fs.writeFile("missing/out", "x")) {
        case ok(n): { println(0); }
        case err(code): { println(code); }
    }
}
LM
for spec in "x86_64 read" "linux-x86 write"; do
    read -r target name <<< "$spec"
    "$root/build/luma" build --target "$target" --release --single-core "$name.lm" -o reference
    "${compiler[@]}" build --target "$target" --release --single-core "$name.lm" -o "$name"
    cmp reference "$name"
done
test "$(./read)" = 'sample file'
test "$(qemu-i386 ./write)" = 2
if "${compiler[@]}" package 2>error.log; then
    echo "ARM64 host claimed to create an archive" >&2
    exit 1
fi
grep -F 'requires the full Linux x86-64 compiler' error.log
