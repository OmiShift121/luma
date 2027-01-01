require "digest"
N = 1048576; SRC = ("0123456789abcdef" * (N / 16)).b.freeze
def loop1 = (x = 42; s = 0; i = 0; while i < 20000000; x = x * 16807 % 2147483647; if x % 2 == 0 then s += x % 7 else s ^= x / 8 end; i += 1; end; s)
def tak(x, y, z) = y < x ? tak(tak(x - 1, y, z), tak(y - 1, z, x), tak(z - 1, x, y)) : z
def fib(n) = n < 2 ? n : fib(n - 1) + fib(n - 2)
def mem = (t = 0; d = "".b; 100.times { |i| d.replace(SRC); d.setbyte(N - 1 - i, 1); t += d.index("\x01"); t += 1 if d == SRC }; t)
def churn = (v = Array.new(1024, ""); t = 0; i = 0; while i < 1000000; v[i % 1024] = "key-" + i.to_s; t += v[i * 7 % 1024].length; i += 1; end; t)
f = { "loop" => -> { loop1 }, "tak" => -> { tak(24, 16, 8) }, "fib" => -> { fib(32) }, "mem" => -> { mem }, "churn" => -> { churn }, "sha1" => -> { Digest::SHA1.hexdigest(SRC) }, "b64" => -> { s = [SRC].pack("m0"); s.length + s.getbyte(s.length / 2) } }[ARGV[0]]
ARGV[1].to_i.times { t = Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond); x = f.call; puts "#{x} #{Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond) - t}" }
