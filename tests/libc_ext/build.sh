#!/bin/sh
# Build the glibc/OpenSSL comparison harness. Linux x86-64 only.
set -e
here=$(cd "$(dirname "$0")" && pwd); out=${1:-/tmp/lcx}
src="$here/../../compiler/backend/x86_64/libc_ext"
mkdir -p "$out"
as --defsym LC_HARNESS=1 -I"$src" "$src/all.s" -o "$out/lc.o"
gcc -O1 -g -fno-builtin -Wall -Wno-misleading-indentation -Wno-deprecated-declarations -no-pie "$here/harness.c" "$out/lc.o" -o "$out/harness" -lcrypto -lpthread
