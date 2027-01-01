use strict; use warnings; no warnings 'recursion'; use integer; use Time::HiRes 'clock_gettime', 'CLOCK_MONOTONIC'; use Digest::SHA 'sha1_hex'; use MIME::Base64;
my $N = 1048576; my $src = "0123456789abcdef" x ($N / 16);
sub loop1 { my ($x, $s) = (42, 0); for (my $i = 0; $i < 20000000; $i++) { $x = $x * 16807 % 2147483647; if ($x % 2 == 0) { $s += $x % 7 } else { $s ^= $x / 8 } } $s }
sub tak { my ($x, $y, $z) = @_; $y < $x ? tak(tak($x - 1, $y, $z), tak($y - 1, $z, $x), tak($z - 1, $x, $y)) : $z }
sub fib { my $n = $_[0]; $n < 2 ? $n : fib($n - 1) + fib($n - 2) }
sub mem { my $t = 0; my $d; for my $i (0 .. 99) { $d = $src; substr($d, $N - 1 - $i, 1) = "\x01"; $t += index($d, "\x01"); $t++ if $d eq $src } $t }
sub churn { my @v = ("") x 1024; my $t = 0; for my $i (0 .. 999999) { $v[$i % 1024] = "key-" . $i; $t += length $v[$i * 7 % 1024] } $t }
my %f = (loop => \&loop1, tak => sub { tak(24, 16, 8) }, fib => sub { fib(32) }, mem => \&mem, churn => \&churn, sha1 => sub { sha1_hex($src) }, b64 => sub { my $s = encode_base64($src, ""); length($s) + ord(substr($s, length($s) / 2, 1)) });
for (1 .. $ARGV[1]) { my $t = clock_gettime(CLOCK_MONOTONIC); my $x = $f{$ARGV[0]}->(); no integer; printf "%s %.0f\n", $x, (clock_gettime(CLOCK_MONOTONIC) - $t) * 1e9 }
