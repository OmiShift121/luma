local N, src = 1048576, ("0123456789abcdef"):rep(65536)
local jit_bit = rawget(_G, "jit") and require("bit")
local xor = jit_bit and jit_bit.bxor or load("return function(a, b) return a ~ b end")()
local floor = math.floor
local function loop() local x, s = 42, 0; for _ = 1, 20000000 do x = x * 16807 % 2147483647; if x % 2 == 0 then s = s + x % 7 else s = xor(s, floor(x / 8)) end end return s end
local function tak(x, y, z) if y < x then return tak(tak(x - 1, y, z), tak(y - 1, z, x), tak(z - 1, x, y)) end return z end
local function fib(n) if n < 2 then return n end return fib(n - 1) + fib(n - 2) end
local function mem() local t = 0; for i = 0, 99 do local d = src:sub(1, N - 1 - i) .. "\1" .. src:sub(N - i + 1); t = t + d:find("\1", 1, true) - 1; if d == src then t = t + 1 end end return t end
local function churn() local v, t = {}, 0; for i = 0, 1023 do v[i] = "" end for i = 0, 999999 do v[i % 1024] = "key-" .. i; t = t + #v[i * 7 % 1024] end return t end
local f = ({ loop = loop, tak = function() return tak(24, 16, 8) end, fib = function() return fib(32) end, mem = mem, churn = churn })[arg[1]]
if not f then os.exit(3) end
for _ = 1, tonumber(arg[2]) do local t = os.clock(); local x = f(); print(("%d %.0f"):format(x, (os.clock() - t) * 1e9)) end
