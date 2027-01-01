proc loop1 {} { set x 42; set s 0; for {set i 0} {$i < 20000000} {incr i} { set x [expr {$x * 16807 % 2147483647}]; if {$x % 2 == 0} { incr s [expr {$x % 7}] } else { set s [expr {$s ^ ($x / 8)}] } }; return $s }
proc tak {x y z} { if {$y < $x} { return [tak [tak [expr {$x - 1}] $y $z] [tak [expr {$y - 1}] $z $x] [tak [expr {$z - 1}] $x $y]] }; return $z }
proc fib {n} { if {$n < 2} { return $n }; expr {[fib [expr {$n - 1}]] + [fib [expr {$n - 2}]]} }
proc churn {} { set v [lrepeat 1024 ""]; set t 0; for {set i 0} {$i < 1000000} {incr i} { lset v [expr {$i % 1024}] "key-$i"; incr t [string length [lindex $v [expr {$i * 7 % 1024}]]] }; return $t }
interp recursionlimit {} 100000
lassign $argv k reps
switch $k { loop { set c loop1 } tak { set c {tak 24 16 8} } fib { set c {fib 32} } churn { set c churn } default { exit 3 } }
set out ""
for {set r 0} {$r < $reps} {incr r} { set t [clock microseconds]; set x [eval $c]; append out "$x [expr {([clock microseconds] - $t) * 1000}]\n" }
puts -nonewline $out
