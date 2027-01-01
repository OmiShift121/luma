"""Draft Luma declarations for C11 prototypes on Linux x86-64 or in portable components."""

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

TARGET = "x86_64-unknown-linux-gnu"
PORTABLE = {
    "x86_64": TARGET,
    "linux-arm64": "aarch64-unknown-linux-gnu",
    "riscv64": "riscv64-unknown-linux-gnu",
    "macos-x86_64": "x86_64-apple-macos11",
    "macos-arm64": "arm64-apple-macos11",
    "windows-x86_64": "x86_64-pc-windows-msvc",
    "windows-arm64": "aarch64-pc-windows-msvc",
}
SCALARS = {
    "signed char": "i8", "unsigned char": "u8",
    "short": "i16", "unsigned short": "u16",
    "int": "i32", "unsigned int": "u32",
    "long": "i64", "unsigned long": "u64",
    "long long": "i64", "unsigned long long": "u64",
    "float": "f32", "double": "f64",
}
RESERVED = set("""
    as break case catch const continue default else enum export extern false fn for
    function if import let null readonly return struct switch true try unsafe while
    of in mut impl self main ptr str bool void isize usize assert panic print println
    asm fnPtr addrOf Vec Map Set Result StringBuilder ok err
""".split()) | set(SCALARS.values())


def identifier(name):
    return re.fullmatch(r"[a-zA-Z_][a-zA-Z_0-9]*", name) and name not in RESERVED


def abi_type(raw, aliases, portable, *, result=False):
    # Clang provides desugared parameter types. Return types can still
    # contain typedefs, including aliases for non-scalar types.
    seen = set()
    name = raw
    pointer = False
    while True:
        name = re.sub(r"\b(const|volatile|restrict)\b", "", name)
        name = " ".join(name.split())
        if name.endswith("*"):
            pointer = True
            name = name.rstrip("* ").strip()
        if name in seen:
            raise ValueError(f"ambiguous typedef {raw!r}")
        if name not in aliases:
            break
        seen.add(name)
        name = aliases[name]
    if pointer:
        if (name in SCALARS or name in {"void", "char"} or
                re.fullmatch(r"(struct|union) [a-zA-Z_]\w*", name)):
            if portable:
                # linux-kernel-c lowers ptr to lm_i64, which changes the C prototype.
                raise ValueError("portable pointer parameters and results require a C wrapper "
                                 "with an integer signature")
            return "ptr"
    elif name in SCALARS:
        if portable and name in ("float", "double"):
            raise ValueError("portable components require integer parameters and results")
        if portable and portable.startswith("windows-") and name in ("long", "unsigned long"):
            return "i32" if name == "long" else "u32"
        return SCALARS[name]
    elif result and name == "void":
        return "void"
    raise ValueError(f"unsupported C type {raw!r}")


def prototype(node, aliases, portable):
    name = node["name"]
    if not identifier(name):
        raise ValueError("name cannot be used verbatim in Luma")
    # The component emitter adds the platform's __USER_LABEL_PREFIX__.
    symbol = "_" + name if portable and portable.startswith("macos-") else name
    if node.get("mangledName", symbol) != symbol:
        raise ValueError("symbol has a different linker name")
    if node.get("storageClass", "extern") != "extern" or node.get("inline"):
        raise ValueError("static or inline function requires an external wrapper")
    if node.get("variadic"):
        raise ValueError("variadic function requires a fixed-arity wrapper")
    if "expansionLoc" in node["loc"]:
        raise ValueError("function name comes from a macro")
    args = node.get("inner", [])
    if any(a["kind"] != "ParmVarDecl" or a.get("inner") for a in args):
        raise ValueError("definitions and attributed declarations require review")
    if len(args) > 16:
        raise ValueError("more than 16 scalar arguments")
    sig = node["type"]["qualType"]
    match = re.fullmatch(r"([^()]+)\(([^()]*)\)", sig)
    if not match or not match[2] or (not args and match[2] != "void"):
        raise ValueError(f"unsupported function type {sig!r}")
    ret = abi_type(match[1].strip(), aliases, portable, result=True)
    params = []
    names = set()
    for i, arg in enumerate(args):
        typ = arg["type"]
        mapped = abi_type(typ.get("desugaredQualType", typ["qualType"]), aliases, portable)
        label = arg.get("name", "")
        if not identifier(label) or label in names:
            label = f"arg{i}"
            while label in names:
                label += "_"
        names.add(label)
        params.append(f"{label}: {mapped}")
    return f'extern "C" function {name}({", ".join(params)}): {ret};'


def generate(args):
    target = PORTABLE.get(args.portable, TARGET)
    cmd = [args.clang, "-target", target, "-x", "c", "-std=c11", "-fno-builtin",
           "-Qunused-arguments", "-Werror=ignored-attributes", "-Werror=unknown-attributes",
           "-fsyntax-only", "-Xclang", "-ast-dump=json"]
    if args.portable:
        cmd.append("-ffreestanding")
    for base in args.include:
        cmd.extend(["-I", base])
    for macro in args.define:
        cmd.extend(["-D", macro])
    cmd.append(args.header.resolve(strict=True))
    tree = json.loads(subprocess.check_output(cmd, timeout=60))
    aliases = {}
    wanted = set(args.only)
    found = {}
    errors = []
    for node in tree["inner"]:
        if node.get("isImplicit"):
            continue
        kind = node["kind"]
        if kind == "TypedefDecl":
            typ = node["type"]
            aliases[node["name"]] = typ.get("desugaredQualType", typ["qualType"])
            continue
        if kind not in {"FunctionDecl", "VarDecl"}:
            continue
        loc = node["loc"].get("expansionLoc", node["loc"])
        name = node["name"]
        if "includedFrom" in loc or (wanted and name not in wanted):
            continue
        try:
            if kind != "FunctionDecl":
                raise ValueError("global variable requires a C accessor")
            found.setdefault(name, prototype(node, aliases, args.portable))
        except ValueError as exc:
            errors.append(f"{args.header}:{loc.get('line', '?')}: {name}: {exc}")
    if errors:
        raise ValueError("\n".join(errors))
    missing = sorted(wanted - found.keys())
    if missing:
        raise ValueError("missing from the requested header: " + ", ".join(missing))
    if not found:
        raise ValueError("no external prototypes found in the requested header")
    abi = f"Portable component for {target}" if args.portable else "Linux x86-64 System V"
    return (f"// {abi}. Review pointer ownership and lifetimes before use.\n"
            + "\n".join(found.values()) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("header", type=Path)
    parser.add_argument("-I", "--include", action="append", default=[])
    parser.add_argument("-D", "--define", action="append", default=[])
    parser.add_argument("--only", action="append", default=[], metavar="SYMBOL",
                        help="select one public function, repeat for several")
    parser.add_argument("--portable", choices=PORTABLE,
                        help="draft integer declarations for linux-kernel-c")
    parser.add_argument("--clang", default="clang", help="Clang executable")
    parser.add_argument("-o", "--output", type=Path, help="create a new file instead of stdout")
    args = parser.parse_args()
    try:
        source = generate(args)
        if args.output:
            with args.output.open("x", encoding="utf-8") as dest:
                dest.write(source)
        else:
            sys.stdout.write(source)
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        print(exc, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
