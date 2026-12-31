#!/usr/bin/env bash
# Cross-compile the self-hosted Luma compiler into standalone zero-dep native host binaries for all 12 platforms.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LUMA="${LUMA:-$ROOT/build/luma}"
DIST="${DIST:-$ROOT/build/dist}"
mkdir -p "$DIST"
# Resolve caller-relative paths before entering the isolated source tree.
DIST="$(cd "$DIST" && pwd)"
if [[ "$LUMA" == */* && "$LUMA" != /* ]]; then LUMA="$PWD/$LUMA"; fi

# Each build gets its own host defaults. Concurrent builds and interrupted
# processes must never change the tracked compiler sources.
src="$(mktemp -d "${TMPDIR:-/tmp}/luma-host.XXXXXXXX")"
trap 'rm -rf "$src"' EXIT
cp -R "$ROOT"/compiler_selfhost/src/. "$src/"
HOST_FILE="$src/host_target.lm"

# Format: <build_target>|<host_default_id>|<host_name>|<output_filename>
PLATFORMS=(
    "x86_64|0|linux-x86_64|luma-linux-x86_64"
    "linux-arm64|1|linux-arm64|luma-linux-arm64"
    "linux-arm32|2|linux-arm32|luma-linux-arm32"
    "linux-x86|3|linux-x86|luma-linux-x86"
    "riscv64|4|linux-riscv64|luma-linux-riscv64"
    "riscv32|5|linux-riscv32|luma-linux-riscv32"
    "macos-arm64|6|macos-arm64|luma-macos-arm64"
    "macos-x86_64|7|macos-x86_64|luma-macos-x86_64"
    "windows-x86_64|8|windows-x86_64|luma-windows-x86_64.exe"
    "windows-x86|9|windows-x86|luma-windows-x86.exe"
    "windows-arm64|10|windows-arm64|luma-windows-arm64.exe"
    "windows-arm32|11|windows-arm32|luma-windows-arm32.exe"
)

for entry in "${PLATFORMS[@]}"; do
    IFS='|' read -r tgt tid hname outname <<< "$entry"
    case "$tgt" in
        x86_64|linux-arm64|macos-arm64|macos-x86_64|windows-x86_64|windows-arm64)
            cat > "$HOST_FILE" <<EOF
import * as fs from "fs";
import { runDriverWithArenas } from "./entry/driver.lm";

export function hostDefaultTarget(): i64 {
    return $tid;
}

export function hostTargetName(): str {
    return "$hname";
}

export function hostReadLine(): str {
    return fs.readLine() ?? "";
}

export function hostBytesToStr(buf: u8[], off: i64, len: i64): str {
    let sb = StringBuilder.new();
    for (let i: i64 = 0; i < len; i = i + 1) {
        sb.appendByte(buf[off + i]);
    }
    return sb.toString();
}

export function hostRun() {
    let ir = Vec<i64>.zeroed(67108864);
    let mem = Vec<u8>.zeroed(167772160);
    let out = Vec<u8>.zeroed(167772160);
    runDriverWithArenas(ir, mem, out);
}
EOF
            ;;
        *)
            cat > "$HOST_FILE" <<EOF
import { runDriverWithArenas } from "./entry/driver.lm";

export function hostDefaultTarget(): i64 {
    return $tid;
}

export function hostTargetName(): str {
    return "$hname";
}

export function hostReadLine(): str {
    return "";
}

export function hostBytesToStr(buf: u8[], off: i64, len: i64): str {
    return "";
}

export function hostRun() {
    let ir: i64[65535] = [0; 65535];
    let mem: u8[65535] = [0; 65535];
    let out: u8[65535] = [0; 65535];
    runDriverWithArenas(ir, mem, out);
}
EOF
            ;;
    esac
    # RISC-V jal has a signed +-1MB direct call range; keep ARM64 NEON loop opts on all
    # other hosts while stubbing them in the temporary copy for riscv64/riscv32 hosts.
    if [[ "$tgt" == "riscv64" || "$tgt" == "riscv32" ]]; then
        printf 'export function a64TryOptComputeFn(ir: i64[], mem: u8[], idx: i64, n: i64): bool { return false; }\n' > "$src/backend/arm64/opt.lm"
        printf 'export function a64TryOptMemFn(ir: i64[], mem: u8[], idx: i64, n: i64): bool { return false; }\n' > "$src/backend/arm64/opt_mem.lm"
    else
        cp "$ROOT/compiler_selfhost/src/backend/arm64/opt.lm" "$src/backend/arm64/opt.lm"
        cp "$ROOT/compiler_selfhost/src/backend/arm64/opt_mem.lm" "$src/backend/arm64/opt_mem.lm"
    fi
    # Diagnostics embed the source name. Keep the random directory out
    # of the binary and the macOS signature that covers it.
    rm -f "$DIST/$outname"
    (cd "$src" && "$LUMA" build --release --single-core --target "$tgt" main.lm -o "$DIST/$outname")
done

# Keep the notices with standalone builds as well as release assets.
mkdir -p "$DIST/LICENSES" "$DIST/docs"
cp "$ROOT/docs/licensing.md" "$DIST/docs/"
cp "$ROOT"/{LICENSE,NOTICE,AUTHORS.md,ADDITIONAL_TERMS.md,TRADEMARK.md} "$DIST/"
cp "$ROOT"/LICENSES/*.txt "$DIST/LICENSES/"

echo "All 12 native host compiler binaries built in $DIST:"
ls -lh "$DIST"
