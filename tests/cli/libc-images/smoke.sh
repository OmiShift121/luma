#!/bin/sh
set -eu
# Only run inside the fresh image prepared by run.sh.
case "${LUMA_TEST_IMAGE:-}" in
    debian|alpine) ;;
    *) echo "Use run.sh to start the image test." >&2; exit 1 ;;
esac
cd /tmp
./luma --version
cat /etc/os-release | grep PRETTY_NAME
id -u
test "$(id -u)" -ne 0
cat >example.lm <<'LM'
extern "C" function strlen(text: str): i64;
function main() { unsafe { println(strlen("native")); } }
LM
fail_link() {
    msg="$1"; shift
    rm -f unexpected
    status=0
    "${test_compiler:-./luma}" build example.lm --release "$@" -o unexpected >diagnostic 2>&1 || status=$?
    echo "expected rejection ($*, exit $status)"
    cat diagnostic
    test "$status" -eq 1 && test ! -e unexpected || exit 1
    grep -Fq "$msg" diagnostic
}
check_pair() {
    libc="$1"
    loader="$2"
    shift 2
    ./luma build example.lm --release --libc "$libc" "$@" -o "$libc"
    readelf -Wl "$libc" >headers
    grep -F "$loader" headers
    test "$(./"$libc")" = 6
    ./luma build example.lm --release --libc "$libc" --static -o "$libc-static"
    readelf -Wl "$libc-static" >headers
    if grep -F INTERP headers; then exit 1; fi
    test "$(./"$libc-static")" = 6
    echo "PASS $libc, correct loader for dynamic, no INTERP for static, both printed 6"
}
if [ "${1:-}" = bare ]; then
    if [ -x ./release-luma ]; then
        ./release-luma --version
        echo 'println(21 * 2);' >standalone.lm
        ./release-luma build standalone.lm --release -o standalone
        test "$(./standalone)" = 42
        # The release uses -lc to request a native link through cc.
        test_compiler=./release-luma fail_link 'native linker (cc) failed' -lc
        echo 'PASS release, standalone printed 42 and native linking failed without cc'
    fi
    fail_link 'native linker (cc) failed' --libc glibc
    fail_link 'musl-gcc' --libc musl
    exit
fi
mkdir /tmp/bin
if [ -e /etc/alpine-release ]; then
    gcc -dumpmachine | grep -- '-linux-musl'
    if ! command -v musl-gcc; then
        fail_link 'musl-gcc' --libc musl
        ln -s /usr/bin/gcc /tmp/bin/musl-gcc
        PATH=/tmp/bin:$PATH
    fi
    fail_link 'gnu_get_libc_version' --libc glibc
else
    # dpkg-deb -x skips Debian's update-alternatives scripts.
    if ! command -v cc; then
        ln -s /usr/bin/gcc /tmp/bin/cc
        PATH=/tmp/bin:$PATH
    fi
    check_pair glibc ld-linux-x86-64 --sysroot=/
    printf '%s\n' '#include <gnu/libc-version.h>' 'const char *version(void) {return gnu_get_libc_version();}' >glibc-only.c
    cc -c glibc-only.c -o glibc-only.o
    ./luma build example.lm --release --libc glibc --link glibc-only.o -o compatible
    test "$(./compatible)" = 6
fi
if [ -x ./release-luma ]; then
    ./release-luma build example.lm --release -lc -o release-native
    readelf -Wl release-native >headers
    case "$LUMA_TEST_IMAGE" in
        debian) grep -F 'ld-linux-x86-64' headers ;;
        alpine) grep -F 'ld-musl-x86_64' headers ;;
    esac
    test "$(./release-native)" = 6
    echo 'PASS release, native build via cc printed 6'
fi
check_pair musl ld-musl-x86_64
fail_link gnu_get_libc_version --libc musl --link glibc-only.o
echo 'PASS rejection of glibc-only native dependency'
