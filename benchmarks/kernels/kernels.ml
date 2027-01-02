let n = 1048576
let loop () = let x = ref 42 and s = ref 0 in for _ = 1 to 20000000 do x := !x * 16807 mod 2147483647; if !x mod 2 = 0 then s := !s + !x mod 7 else s := !s lxor (!x / 8) done; !s
let rec tak x y z = if y < x then tak (tak (x - 1) y z) (tak (y - 1) z x) (tak (z - 1) x y) else z
let rec fib n = if n < 2 then n else fib (n - 1) + fib (n - 2)
let src = Bytes.init n (fun i -> "0123456789abcdef".[i land 15])
let dst = Bytes.create n
let mem () = let t = ref 0 in for i = 0 to 99 do Bytes.blit src 0 dst 0 n; Bytes.set dst (n - 1 - i) '\001'; t := !t + Bytes.index dst '\001'; if Bytes.equal dst src then incr t done; !t
let churn () = let v = Array.make 1024 "" and t = ref 0 in for i = 0 to 999999 do v.(i land 1023) <- "key-" ^ string_of_int i; t := !t + String.length v.(i * 7 land 1023) done; !t
let () = for _ = 1 to int_of_string Sys.argv.(2) do
  let t = Unix.gettimeofday () in
  let x = match Sys.argv.(1) with "loop" -> loop () | "tak" -> tak (Sys.opaque_identity 24) 16 8 | "fib" -> fib (Sys.opaque_identity 32) | "mem" -> mem () | "churn" -> churn () | _ -> exit 3 in
  Printf.printf "%d %.0f\n" x ((Unix.gettimeofday () -. t) *. 1e9) done
