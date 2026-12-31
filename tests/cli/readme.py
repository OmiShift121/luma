"""Run the README examples on Linux from a release source tree."""
from pathlib import Path
import re
import subprocess
import tempfile


root = Path(__file__).resolve().parents[2]
compiler = root / "build/luma"
readme = (root / "README.md").read_text()
for link in re.findall(r"\]\(([^)]+)\)", readme):
    if not link.startswith(("https://", "#")) and not (root / link.split("#")[0]).exists():
        raise SystemExit(f"Missing README link target {link}")

program, = re.findall(r"```ts\n(.*?)```", readme, re.S)
with tempfile.TemporaryDirectory() as tmp:
    source = Path(tmp) / "total.lm"
    source.write_text(program)
    output = subprocess.check_output([compiler, source], cwd=tmp, text=True, timeout=10)
    if output != "39\n":
        raise SystemExit(f"Unexpected README example result {output!r}")
    subprocess.run([compiler, "new", "hello"], cwd=tmp, check=True, timeout=10)
    subprocess.run([compiler, "run"], cwd=Path(tmp) / "hello", check=True, timeout=10)
