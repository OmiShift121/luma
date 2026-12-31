#!/usr/bin/env bash
# Cross-compile the self-hosted Luma compiler into standalone zero-dep native host binaries for all 12 platforms.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LUMA="${LUMA:-$ROOT/build/luma}"
DIST="${DIST:-$ROOT/build/dist}"
# Python on Windows supplies drive-qualified paths to MSYS2 Bash.
if command -v cygpath >/dev/null 2>&1; then
    if [[ "$LUMA" == ?:* ]]; then LUMA="$(cygpath -u "$LUMA")"; fi
    if [[ "$DIST" == ?:* ]]; then DIST="$(cygpath -u "$DIST")"; fi
fi
host=""
if (( $# )); then
    if [[ $# != 2 || $1 != --host || -z $2 ]]; then
        echo "usage: $0 [--host native|HOST]" >&2
        exit 2
    fi
    host=$2
    if [[ $host == native ]]; then
        # The full compiler can be running through Rosetta.
        host="$("$LUMA" targets native)"
        [[ -n $host ]] || exit 1
    fi
fi
mkdir -p "$DIST"
# Resolve caller-relative paths before entering the isolated source tree.
DIST="$(cd "$DIST" && pwd)"
if [[ "$LUMA" == */* && "$LUMA" != /* ]]; then LUMA="$PWD/$LUMA"; fi

# Each build gets its own host defaults. Concurrent builds and interrupted
# processes must never change the tracked compiler sources.
src="$(mktemp -d "${TMPDIR:-/tmp}/luma-host.XXXXXXXX")"
trap 'rm -rf "$src"' EXIT
cp "$ROOT"/compiler_selfhost/src/*.lm "$src/"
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
    if [[ -n $host && $host != "$hname" ]]; then continue; fi
    case "$tgt" in
        x86_64|linux-arm64|macos-arm64|macos-x86_64|windows-x86_64|windows-arm64)
            cat > "$HOST_FILE" <<EOF
import * as fs from "fs";

export function hostDefaultTarget(): i64 {
    return $tid;
}

export function hostTargetName(): str {
    return "$hname";
}

export function hostReadLine(): str {
    return fs.readLine() ?? "";
}
EOF
            ;;
        *)
            cat > "$HOST_FILE" <<EOF
import * as os from "os";

export function hostDefaultTarget(): i64 {
    return $tid;
}

export function hostTargetName(): str {
    return "$hname";
}

export function hostReadLine(): str {
    println("error[E0501]: check --batch requires a compiler host with stdin line support");
    os.exit(1);
    return "";
}
EOF
            ;;
    esac
    # Diagnostics embed the source name. Keep the random directory out
    # of the binary and the macOS signature that covers it.
    (cd "$src" && "$LUMA" build --release --single-core --target "$tgt" main.lm -o "$DIST/$outname")
    if [[ -n $host ]]; then exit 0; fi
done

if [[ -n $host ]]; then
    echo "unknown compiler host: $host" >&2
    exit 2
fi
echo "All 12 native host compiler binaries built in $DIST:"
ls -lh "$DIST"
