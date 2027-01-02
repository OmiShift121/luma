import java.security.MessageDigest;
import java.util.*;
public class Kernels {
  static final int N = 1048576; static byte[] src = new byte[N], dst = new byte[N];
  static long loop() { long x = 42, s = 0; for (int i = 0; i < 20000000; i++) { x = x * 16807 % 2147483647; if (x % 2 == 0) s += x % 7; else s ^= x / 8; } return s; }
  static long tak(long x, long y, long z) { return y < x ? tak(tak(x - 1, y, z), tak(y - 1, z, x), tak(z - 1, x, y)) : z; }
  static long fib(long n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }
  static int find(byte[] a, byte b) { for (int i = 0; i < a.length; i++) if (a[i] == b) return i; return -1; }
  static long mem() { long t = 0; for (int i = 0; i < 100; i++) { System.arraycopy(src, 0, dst, 0, N); dst[N - 1 - i] = 1; t += find(dst, (byte) 1); if (Arrays.equals(dst, src)) t++; } return t; }
  static long churn() { String[] v = new String[1024]; Arrays.fill(v, ""); long t = 0; for (int i = 0; i < 1000000; i++) { v[i % 1024] = "key-" + i; t += v[(int) (i * 7L % 1024)].length(); } return t; }
  public static void main(String[] a) throws Exception { for (int i = 0; i < N; i++) src[i] = (byte) "0123456789abcdef".charAt(i % 16);
    StringBuilder out = new StringBuilder();
    for (int r = Integer.parseInt(a[1]); r-- > 0;) { long t = System.nanoTime(); String o = switch (a[0]) { case "loop" -> "" + loop(); case "tak" -> "" + tak(24, 16, 8); case "fib" -> "" + fib(32); case "mem" -> "" + mem(); case "churn" -> "" + churn(); case "sha1" -> HexFormat.of().formatHex(MessageDigest.getInstance("SHA-1").digest(src)); default -> { byte[] s = Base64.getEncoder().encode(src); yield "" + (s.length + s[s.length / 2]); } };
      out.append(o).append(" ").append(System.nanoTime() - t).append("\n"); }
    System.out.print(out); } }
