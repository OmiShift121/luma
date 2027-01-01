"""Production fixtures available in the Python standard library."""
import gzip
import hashlib
import time
import zlib
from pathlib import Path

data = (b"Luma-Zero-Dependency-Pure-Assembly-Production-Benchmark-2026!! " * 2048)[:65536]
start = time.monotonic_ns()
for _ in range(128):
    encoded = gzip.compress(data)
print("gz_enc", time.monotonic_ns() - start)
Path("encoded.gz").write_bytes(encoded)
start = time.monotonic_ns()
for _ in range(128):
    decoded = gzip.decompress(encoded)
print("gz_dec", time.monotonic_ns() - start)
Path("decoded").write_bytes(decoded)
start = time.monotonic_ns()
total = sum(zlib.crc32(data) for _ in range(4096))
print("crc32", time.monotonic_ns() - start, total)
start = time.monotonic_ns()
for _ in range(512):
    digest = hashlib.sha384(data).hexdigest()
print("sha384", time.monotonic_ns() - start, digest)
