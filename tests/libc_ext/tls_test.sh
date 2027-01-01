#!/bin/sh
# TLS builtins against local OpenSSL servers: success, wrong name, untrusted CA,
# expired certificate, TLS 1.2, and an old-protocol server. Usage: tls_test.sh LUMA
luma=$1; here=$(cd "$(dirname "$0")" && pwd); t=$(mktemp -d); cd "$t" || exit 1
"$luma" build "$here/tls_get.lm" -o get || exit 1
"$luma" build "$here/tls_loop.lm" -o loop || exit 1
ca() { openssl req -x509 -newkey rsa:2048 -nodes -keyout $1.key -out $1.pem -days 30 -subj "/CN=$1" 2>/dev/null; }
leaf() { openssl req -newkey rsa:2048 -nodes -keyout $1.key -out $1.csr -subj "/CN=$1" 2>/dev/null
  printf "subjectAltName=DNS:good.test\n" > ext; openssl x509 -req -in $1.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out $1.pem $2 -extfile ext 2>/dev/null; }
ca ca; ca other; leaf good "-days 30"; leaf old "-not_before 20200101000000Z -not_after 20210101000000Z"
openssl s_server -quiet -www -accept 24431 -cert good.pem -key good.key >/dev/null 2>&1 & a=$!
openssl s_server -quiet -www -accept 24432 -cert good.pem -key good.key -tls1_2 >/dev/null 2>&1 & b=$!
openssl s_server -quiet -www -accept 24433 -cert old.pem -key old.key >/dev/null 2>&1 & c=$!
openssl s_server -quiet -www -accept 24434 -cert good.pem -key good.key -tls1_1 -cipher ALL:@SECLEVEL=0 >/dev/null 2>&1 & d=$!
sleep 1; bad=0
try() { got=$(timeout 30 ./get $2 $3 $4 $5 2>&1 | head -1); case "$got" in "$6"*) echo "ok   $1: $got";; *) echo "FAIL $1: $got"; bad=1;; esac; }
ok="HTTP/1.0 200"; no="handshake rejected"
try "TLS 1.3" 127.0.0.1 24431 ca.pem good.test "$ok"
try "TLS 1.2" 127.0.0.1 24432 ca.pem good.test "$ok"
try "wrong host name" 127.0.0.1 24431 ca.pem bad.test "$no"
try "untrusted CA" 127.0.0.1 24431 other.pem good.test "$no"
try "expired certificate" 127.0.0.1 24433 ca.pem good.test "$no"
try "TLS 1.1 server" 127.0.0.1 24434 ca.pem good.test "$no"
try "missing CA file" 127.0.0.1 24431 none.pem good.test "ca"
if got=$(timeout 60 ./loop 24431 ca.pem ${LOOPS:-150}); then echo "ok   no leaks: $got"; else echo "FAIL leaks: $got"; bad=1; fi
if [ -n "$LIVE" ]; then
  try "real site" example.com 443 /etc/ssl/certs/ca-certificates.crt example.com "HTTP/1.1 200"
  try "real site, wrong name" example.com 443 /etc/ssl/certs/ca-certificates.crt wrong.invalid "$no"
fi
kill $a $b $c $d; rm -rf "$t"; exit $bad
