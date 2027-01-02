#!/bin/sh
# C library builtins, end to end. Usage: all.sh LUMA [iterations] [seed]
# Needs Linux x86-64. Parts that need gcc or OpenSSL say so when they are skipped.
luma=$(cd "$(dirname "$1")" && pwd)/$(basename "$1"); n=${2:-20000}; seed=${3:-1}; here=$(cd "$(dirname "$0")" && pwd)
[ "$(uname -sm)" = "Linux x86_64" ] || { echo "skipped: needs Linux x86-64"; exit 0; }
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT; fail=0
part() { name=$1; shift; (timeout 250 "$@" > "$t/$name.log" 2>&1; echo $? > "$t/$name.rc") & parts="$parts $name"; }
for p in all_builtins threads leaks echo_server; do "$luma" build "$here/$p.lm" -o "$t/$p" > "$t/build.log" 2>&1 || { cat "$t/build.log"; exit 1; }; done
part native "$t/all_builtins"; wait            # uses a fixed port, so not at the same time as linked
part threads "$t/threads"
part leaks "$t/leaks"
if command -v cc > /dev/null; then
  "$luma" build "$here/all_builtins.lm" -lm -o "$t/linked" > "$t/build.log" 2>&1 || { cat "$t/build.log"; exit 1; }
  part linked "$t/linked"
  if [ -f /usr/include/openssl/ssl.h ]; then
    part tls sh "$here/tls_test.sh" "$luma"
    part harness env LCX_OUT="$t/lcx" sh "$here/run.sh" "$n" "$seed"
    cc -O2 -w "$here/echo.c" -o "$t/echo"
    cat > "$t/echo.sh" <<S
"$t/echo_server" 44345 & sleep 1; "$t/echo" load 44345 200 3 quit
S
    part echo sh "$t/echo.sh"
  else echo "skipped: TLS, harness and echo load need the OpenSSL headers"; fi
else echo "skipped: linked programs need cc"; fi
wait
for p in $parts; do rc=$(cat "$t/$p.rc"); [ "$rc" = 0 ] && s=ok || { s="FAILED ($rc)"; fail=1; }
  echo "== $p: $s"; if [ "$rc" = 0 ]; then tail -1 "$t/$p.log"; else tail -20 "$t/$p.log"; fi; done
exit $fail
