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

# Each build gets its own isolated copy so all 12 platforms compile safely in parallel.
tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/luma-host.XXXXXXXX")"
trap 'rm -rf "$tmp_root"' EXIT
cp -R "$ROOT"/compiler_selfhost/src/. "$tmp_root/base"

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

build_one() {
    local entry="$1"
    local tgt tid hname outname src HOST_FILE
    IFS='|' read -r tgt tid hname outname <<< "$entry"
    src="$tmp_root/$tgt"
    cp -R "$tmp_root/base" "$src"
    HOST_FILE="$src/host_target.lm"
    case "$tgt" in
        x86_64|linux-arm64|macos-arm64|macos-x86_64|windows-x86_64|windows-arm64)
            cat > "$HOST_FILE" <<EOF
import * as fs from "fs";
import * as os from "os";
import { ST_CODE_LEN, ST_RO_LEN } from "./common/defs.lm";
import {
    runCliFastPath, parseDriverCli64, loadSourcesForTier,
    compileTierBody, finishEmitTier, runBatchCheckTier
} from "./entry/driver.lm";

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

function hostLoadTier(mem: u8[], fileArgIdx: i64[], flagsPacked: i64, maxSrc: i64): i64 {
    let scratch = Vec<u8>.zeroed(maxSrc + 16);
    return loadSourcesForTier(mem, scratch, fileArgIdx, flagsPacked, maxSrc);
}

function hostCompileTier(tier: i64, mem: u8[], hdr: i64[], fileArgIdx: i64[], flagsPacked: i64): i64 {
    let maxSrc: i64 = 98000;
    let irCap: i64 = 65536;
    if (tier == 2) { maxSrc = 3145000; irCap = 1572864; }
    else if (tier == 3) { maxSrc = 134217000; irCap = 67108864; }
    const loaded = hostLoadTier(mem, fileArgIdx, flagsPacked, maxSrc);
    if (loaded == -2) {
        if (tier < 3) { return 2; }
        println("error: combined source exceeds self-hosted buffer");
        return 1;
    }
    if (loaded < 0) { return 1; }
    let ir = Vec<i64>.zeroed(irCap);
    return compileTierBody(tier, ir, mem, hdr, loaded, (flagsPacked >> 8) & 255);
}

function hostTryTier(tier: i64, fileArgIdx: i64[], flagsPacked: i64): i64 {
    let memCap: i64 = 131072;
    if (tier == 2) { memCap = 4194304; }
    else if (tier == 3) { memCap = 167772160; }
    let mem = Vec<u8>.zeroed(memCap);
    let hdr: i64[82] = [0; 82];
    const rc = hostCompileTier(tier, mem, hdr, fileArgIdx, flagsPacked);
    if (rc != 0) { return rc; }
    const mode = (flagsPacked >> 8) & 255;
    if (mode == 1) { return 0; }
    let outCap = hdr[ST_CODE_LEN()] + hdr[ST_RO_LEN()] + 131072;
    if (outCap < 131072) { outCap = 131072; }
    let out = Vec<u8>.zeroed(outCap);
    return finishEmitTier(hdr, mem, out, mode, fileArgIdx[66]);
}

export function hostRun() {
    runCliFastPath();
    let fileArgIdx: i64[68] = [0; 68];
    const flags = parseDriverCli64(fileArgIdx);
    const mode = (flags >> 8) & 255;
    if (mode == 1 && ((flags >> 24) & 1) != 0) {
        let ir = Vec<i64>.zeroed(67108864);
        let mem = Vec<u8>.zeroed(167772160);
        runBatchCheckTier(ir, mem, flags & 255);
        os.exit(0);
    }
    let rc = hostTryTier(1, fileArgIdx, flags);
    if (rc == 2) { rc = hostTryTier(2, fileArgIdx, flags); }
    if (rc == 2) { rc = hostTryTier(3, fileArgIdx, flags); }
    if (rc != 0) { os.exit(1); }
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
    fi
    # Diagnostics embed the source name. Keep the random directory out
    # of the binary and the macOS signature that covers it.
    rm -f "$DIST/$outname"
    (cd "$src" && "$LUMA" build --release --single-core --target "$tgt" main.lm -o "$DIST/$outname") > "$tmp_root/$tgt.log" 2>&1
}

pids=()
for entry in "${PLATFORMS[@]}"; do
    build_one "$entry" &
    pids+=($!)
done
fail=0
for i in "${!PLATFORMS[@]}"; do
    IFS='|' read -r tgt _ _ _ <<< "${PLATFORMS[$i]}"
    if ! wait "${pids[$i]}"; then
        fail=1
    fi
    cat "$tmp_root/$tgt.log"
done
if [[ "$fail" -ne 0 ]]; then
    exit 1
fi

# Keep the notices with standalone builds as well as release assets.
mkdir -p "$DIST/LICENSES" "$DIST/docs"
cp "$ROOT/docs/licensing.md" "$DIST/docs/"
cp "$ROOT"/{LICENSE,NOTICE,AUTHORS.md,ADDITIONAL_TERMS.md,TRADEMARK.md} "$DIST/"
cp "$ROOT"/LICENSES/*.txt "$DIST/LICENSES/"

echo "All 12 native host compiler binaries built in $DIST:"
ls -lh "$DIST"
