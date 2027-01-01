<?php
const N = 1048576; ini_set("memory_limit", "512M"); $src = str_repeat("0123456789abcdef", N / 16);
function loop1() { $x = 42; $s = 0; for ($i = 0; $i < 20000000; $i++) { $x = $x * 16807 % 2147483647; if ($x % 2 == 0) $s += $x % 7; else $s ^= $x >> 3; } return $s; }
function tak($x, $y, $z) { return $y < $x ? tak(tak($x - 1, $y, $z), tak($y - 1, $z, $x), tak($z - 1, $x, $y)) : $z; }
function fib($n) { return $n < 2 ? $n : fib($n - 1) + fib($n - 2); }
function mem() { global $src; $t = 0; for ($i = 0; $i < 100; $i++) { $d = $src; $d[N - 1 - $i] = "\x01"; $t += strpos($d, "\x01"); if ($d === $src) $t++; } return $t; }
function churn() { $v = array_fill(0, 1024, ""); $t = 0; for ($i = 0; $i < 1000000; $i++) { $v[$i % 1024] = "key-" . $i; $t += strlen($v[$i * 7 % 1024]); } return $t; }
$f = ["loop" => "loop1", "tak" => fn() => tak(24, 16, 8), "fib" => fn() => fib(32), "mem" => "mem", "churn" => "churn", "sha1" => fn() => sha1($src), "b64" => function () use ($src) { $s = base64_encode($src); return strlen($s) + ord($s[intdiv(strlen($s), 2)]); }][$argv[1]];
$out = "";
for ($r = (int)$argv[2]; $r-- > 0;) { $t = hrtime(true); $x = $f(); $out .= $x . " " . (hrtime(true) - $t) . "\n"; }
echo $out;
