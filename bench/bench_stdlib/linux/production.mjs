// A local reference using the same fixture and test-only keys as production.lm.
import crypto from "node:crypto";
import zlib from "node:zlib";
import { writeFileSync } from "node:fs";

const pat = "Luma-Zero-Dependency-Pure-Assembly-Production-Benchmark-2026!! ";
const data = Buffer.from(pat.repeat(2048).slice(0, 65536));
function run(name, count, op, check = () => "") {
  let result;
  const start = process.hrtime.bigint();
  for (let i = 0; i < count; i++) result = op(i);
  const ns = Number(process.hrtime.bigint() - start);
  console.log(name, ns, check(result));
  return result;
}

const gz = run("gz_enc", 128, () => zlib.gzipSync(data));
writeFileSync("encoded.gz", gz);
writeFileSync("decoded", run("gz_dec", 128, () => zlib.gunzipSync(gz)));
let sum = 0;
run("crc32", 4096, () => sum += zlib.crc32(data), n => n);
for (const [name, alg, count, size] of [
  ["aes_gcm", "aes-128-gcm", 1024, 16],
  ["chacha", "chacha20-poly1305", 512, 32],
]) {
  if (name === "chacha" && typeof Bun !== "undefined") continue;
  const key = Buffer.from(Array.from({length: size}, (_, i) => i + 1));
  const iv = Buffer.alloc(12);
  const sealed = run(name, count, i => {
    iv.writeUInt16BE(i, 10);
    const cipher = crypto.createCipheriv(alg, key, iv, {authTagLength: 16});
    const encrypted = cipher.update(data);
    return [encrypted, cipher.final(), cipher.getAuthTag()];
  });
  writeFileSync(name, Buffer.concat(sealed));
}
run("sha384", 512, () => crypto.createHash("sha384").update(data).digest("hex"), s => s);
