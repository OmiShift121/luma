#!/usr/bin/env bash
# Compare the PR merge with its first parent on the same ARM64 runner.
# Both assembly compilers build identical source from the current checkout.
set -euo pipefail
set -- --selfhost "$1" --output "$2"
if [[ "${GITHUB_EVENT_NAME:-}" == pull_request ]]; then
    base="$(git rev-parse HEAD^1)"
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' EXIT
    git archive "$base" Makefile VERSION compiler tools | tar -xf - -C "$work"
    make -C "$work" -j2 LUMA_COMMIT="${base:0:7}" LUMA_COMMIT_FULL="$base"
    set -- "$@" --baseline "$work/build/luma"
fi
python3 -B bench/race/compare_compilers.py "$@"
