"""Check x86-64 loop selection independently of timing and execute each spelling."""

from pathlib import Path
import subprocess
import sys
import tempfile


# Short instruction sequences unique to these fast paths in the test programs.
WHEEL = bytes.fromhex("69 c6 ab aa aa aa 3d 55 55 55 55")  # divisibility by 3
SWAR = bytes.fromhex("69 f6 01 0a 00 00 c1 ee 08")  # multiply by 2561, shift


def check(source, marker, expected, *, fast=True, trap=None, flags=()):
    src.write_text(source)
    mode = [] if trap else ["--release"]  # debug traps include the operator's location
    subprocess.run([luma, "build", *mode, "--single-core", *flags, src, "-o", exe],
                   check=True, stdout=subprocess.DEVNULL)
    result = subprocess.run([exe], capture_output=True, text=True, timeout=5)
    assert result.returncode == (101 if trap else 0), (source, result)
    assert result.stdout.splitlines() == expected, (source, result)
    if trap:
        assert trap in result.stderr, (source, result)
    if (marker in exe.read_bytes()) != fast:
        misses.append(source)


def trial():
    for cond in ("d * d <= x", "x >= d * d", "observe(x) >= d * d"):
        pure = "observe" not in cond
        helper = "" if pure else "function observe(x: i64): i64 { println(x); return x; }"
        args = [2, 4, 49, 121, 127, 4294967291, 4294967297, 4294967311] if pure else [5]
        calls = "".join(f"test({x});" for x in args)
        check(f"""{helper}
function test(x: i64) {{
    let d = 2;
    while ({cond}) {{
        if (x % d == 0) {{ break; }}
        d += 1;
    }}
    if (d * d > x) {{ println(x); }}
}}
function main() {{ {calls} }}
""", WHEEL, ["2", "127", "4294967291", "4294967311"] if pure else ["5"] * 3, fast=pure)


def decimals():
    for expr in ("(v * 10 + c) - 48", "v * 10 + (c - 48)"):
        def scan(text, *, update=expr, initial=0, **kwargs):
            check(f"""function test(text: str) {{
    let s = {initial};
    let v = 0;
    for (const i of 0..19) {{
        let c = text[i] as i64;
        if (c == 44) {{
            s = (s * 31 + v) & 65535;
            v = 0;
        }} else {{
            v = {update};
        }}
    }}
    println(s);
    println(v);
}}
function observe(c: i64): i64 {{ println(c); return c; }}
function main() {{ test("{text}"); }}
""", SWAR, **kwargs)

        scan("12345,6789,00000123", expected=[str((12345 * 31 + 6789) & 65535), "123"])
        scan("123", expected=[], trap="bounds")
        scan("," * 19, initial=9223372036854775807, expected=[], trap=f"integer overflow at {src}:7:20")
        # '&' contributes -10, leaving -922337203685477580 before the final byte.
        scan("&77662796314522420(", expected=["0", "-9223372036854775808"])
        # Adding the raw byte to 9223372036854775800 overflows before subtracting 48.
        if expr.startswith("("):
            scan("9223372036854775807", expected=[], trap=f"integer overflow at {src}:10:25")
            scan("&77662796314522420!", expected=[], trap=f"integer overflow at {src}:10:30")
        else:
            scan("9223372036854775807", expected=["0", "9223372036854775807"])
            scan("9223372036854775808", expected=[], trap=f"integer overflow at {src}:10:24")
            scan("9223372036854775810", expected=[], trap=f"integer overflow at {src}:10:19")
            scan("&77662796314522420!", expected=[], trap=f"integer overflow at {src}:10:24")
            scan("," * 17 + "12", update="v * 10 + (observe(c) - 48)",
                 expected=["49", "50", "0", "12"], fast=False)
        scan("9223372036854775808", expected=["0", "-9223372036854775808"],
             flags=["--no-overflow-checks"])


with tempfile.TemporaryDirectory() as tmp:
    luma = Path(sys.argv[1]).resolve()
    src = Path(tmp) / "test.lm"
    exe = Path(tmp) / "test"
    misses = []
    trial()
    decimals()
    assert not misses, "\n".join(["Unexpected fast path selection:", *misses])
