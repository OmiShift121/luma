#!/usr/bin/env bash
# Build one freestanding Luma component using a prepared Linux build tree.
# Kbuild picks the ABI, architecture flags and instrumentation.
set -euo pipefail

if [[ $# != 4 || $3 != *.lm || $4 != *.o || ! -f $1/.config ]]; then
    echo 'usage: kbuild.sh <configured-kernel-build-dir> <ARCH> <input.lm> <output.o>' >&2
    echo 'Pass the kernel output directory after modules_prepare. Set LLVM or CROSS_COMPILE as for the kernel build.' >&2
    exit 2
fi
here=$(cd "$(dirname "$0")" && pwd)
luma=${LUMA:-"$here/../../build/luma"}
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
"$luma" build --target linux-kernel-c --release "$3" -o "$work/component.c"
printf 'obj-m := component.o\n' > "$work/Kbuild"
make -C "$1" ARCH="$2" M="$(realpath "$work")" component.o
# Only replace the requested destination after both compilers succeed.
mv -fT -- "$work/component.o" "$4"
