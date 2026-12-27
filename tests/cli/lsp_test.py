#!/usr/bin/env python3
"""End-to-end LSP 3.17 JSON-RPC stdio integration test for `luma lsp`."""

import json
import subprocess
import sys
import tempfile
from pathlib import Path


def send_msg(proc: subprocess.Popen, payload: dict) -> None:
    body = json.dumps(payload).encode("utf-8")
    header = f"Content-Length: {len(body)}\r\n\r\n".encode("ascii")
    assert proc.stdin is not None
    proc.stdin.write(header + body)
    proc.stdin.flush()


def recv_msg(proc: subprocess.Popen) -> dict:
    assert proc.stdout is not None
    content_length = None
    while True:
        line = proc.stdout.readline()
        if not line:
            raise EOFError("LSP server closed stdout unexpectedly")
        line_s = line.decode("ascii").strip()
        if not line_s:
            break
        if line_s.lower().startswith("content-length:"):
            content_length = int(line_s.split(":", 1)[1].strip())
    assert content_length is not None, "Missing Content-Length header"
    body = b""
    while len(body) < content_length:
        chunk = proc.stdout.read(content_length - len(body))
        if not chunk:
            raise EOFError("Truncated LSP body")
        body += chunk
    return json.loads(body.decode("utf-8"))


def main() -> None:
    luma = sys.argv[1] if len(sys.argv) > 1 else "./build/luma"

    # Check `luma help lsp`
    help_out = subprocess.check_output([luma, "help", "lsp"], text=True, timeout=10)
    assert "Usage: luma lsp" in help_out, f"unexpected help output: {help_out!r}"

    with tempfile.TemporaryDirectory(prefix="luma_lsp_") as tmp:
        tmp_path = Path(tmp)
        helper_file = tmp_path / "helper.lm"
        helper_file.write_text(
            "export function helperDouble(n: i64): i64 {\n"
            "    return n * 2;\n"
            "}\n",
            encoding="utf-8",
        )
        main_file = tmp_path / "main.lm"
        main_uri = f"file://{main_file}"

        proc = subprocess.Popen(
            [luma, "lsp"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        try:
            # 1. initialize
            send_msg(proc, {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "initialize",
                "params": {"processId": None, "rootUri": f"file://{tmp_path}", "capabilities": {}},
            })
            resp = recv_msg(proc)
            assert resp["id"] == 1
            caps = resp["result"]["capabilities"]
            assert caps["textDocumentSync"] == 1
            assert caps["hoverProvider"] is True
            assert caps["definitionProvider"] is True
            assert caps["documentFormattingProvider"] is True
            assert caps["documentSymbolProvider"] is True
            assert "." in caps["completionProvider"]["triggerCharacters"]
            assert resp["result"]["serverInfo"]["name"] == "luma-lsp"

            # 2. initialized
            send_msg(proc, {"jsonrpc": "2.0", "method": "initialized", "params": {}})

            # 3. didOpen with deliberate type error & immutability error
            bad_src = (
                "function main() {\n"
                "    const x: i64 = \"wrong\";\n"
                "    x = 5;\n"
                "}\n"
            )
            send_msg(proc, {
                "jsonrpc": "2.0",
                "method": "textDocument/didOpen",
                "params": {
                    "textDocument": {
                        "uri": main_uri,
                        "languageId": "luma",
                        "version": 1,
                        "text": bad_src,
                    }
                },
            })
            diag_msg = recv_msg(proc)
            assert diag_msg["method"] == "textDocument/publishDiagnostics"
            assert diag_msg["params"]["uri"] == main_uri
            diags = diag_msg["params"]["diagnostics"]
            assert len(diags) >= 2, f"expected >=2 diagnostics, got {diags}"
            codes = {d["code"] for d in diags}
            assert "E0401" in codes and "E0201" in codes, f"unexpected codes: {codes}"
            assert diags[0]["range"]["start"]["line"] == 1

            # 4. didChange fixing the code (with imports, structs, enums, Vec<Point>, Point?)
            good_src = (
                "import { helperDouble } from \"./helper\";\n"
                "struct Point {\n"
                "    x: i64;\n"
                "    y: i64;\n"
                "}\n"
                "enum Color {\n"
                "    Red,\n"
                "    Green,\n"
                "    Blue\n"
                "}\n"
                "function addPt(a: Point, b: Point): Point {\n"
                "    return Point { x: a.x + b.x, y: a.y + b.y };\n"
                "}\n"
                "function main() {\n"
                "    let pts = Vec<Point>.new();\n"
                "    pts.push(Point { x: 1, y: 2 });\n"
                "    const p = addPt(pts[0], Point { x: 3, y: 4 });\n"
                "    const d = helperDouble(p.x);\n"
                "    const c = Color.Red;\n"
                "    let   ugly=d+1;\n"
                "    println(ugly);\n"
                "}\n"
            )
            send_msg(proc, {
                "jsonrpc": "2.0",
                "method": "textDocument/didChange",
                "params": {
                    "textDocument": {"uri": main_uri, "version": 2},
                    "contentChanges": [{"text": good_src}],
                },
            })
            diag_msg2 = recv_msg(proc)
            assert diag_msg2["method"] == "textDocument/publishDiagnostics"
            assert diag_msg2["params"]["diagnostics"] == [], f"expected 0 diags, got {diag_msg2}"

            # 5. Hover on function call `addPt` (line 16, col 15)
            send_msg(proc, {
                "jsonrpc": "2.0",
                "id": 2,
                "method": "textDocument/hover",
                "params": {"textDocument": {"uri": main_uri}, "position": {"line": 16, "character": 15}},
            })
            hov = recv_msg(proc)
            assert hov["id"] == 2
            val = hov["result"]["contents"]["value"]
            assert "function addPt(a: Point, b: Point): Point" in val, f"bad fn hover: {val!r}"

            # Hover on struct `Point` (line 10, col 19)
            send_msg(proc, {
                "jsonrpc": "2.0",
                "id": 3,
                "method": "textDocument/hover",
                "params": {"textDocument": {"uri": main_uri}, "position": {"line": 10, "character": 19}},
            })
            hov_st = recv_msg(proc)
            val_st = hov_st["result"]["contents"]["value"]
            assert "struct Point" in val_st and "x: i64;" in val_st, f"bad struct hover: {val_st!r}"

            # Hover on local var `pts` (line 15, col 5)
            send_msg(proc, {
                "jsonrpc": "2.0",
                "id": 4,
                "method": "textDocument/hover",
                "params": {"textDocument": {"uri": main_uri}, "position": {"line": 15, "character": 5}},
            })
            hov_var = recv_msg(proc)
            val_var = hov_var["result"]["contents"]["value"]
            assert "let pts: Vec<Point>" in val_var, f"bad var hover: {val_var!r}"

            # Hover on enum `Color` (line 18, col 15)
            send_msg(proc, {
                "jsonrpc": "2.0",
                "id": 5,
                "method": "textDocument/hover",
                "params": {"textDocument": {"uri": main_uri}, "position": {"line": 18, "character": 15}},
            })
            hov_en = recv_msg(proc)
            val_en = hov_en["result"]["contents"]["value"]
            assert "enum Color" in val_en and "Red" in val_en, f"bad enum hover: {val_en!r}"

            # 6. Go-to-definition: local fn `addPt` (line 16, col 15 -> line 10)
            send_msg(proc, {
                "jsonrpc": "2.0",
                "id": 6,
                "method": "textDocument/definition",
                "params": {"textDocument": {"uri": main_uri}, "position": {"line": 16, "character": 15}},
            })
            def_fn = recv_msg(proc)
            assert def_fn["result"]["uri"] == main_uri
            assert def_fn["result"]["range"]["start"]["line"] == 10, f"bad def line: {def_fn}"

            # Go-to-definition: cross-file imported fn `helperDouble` (line 17, col 16 -> helper.lm line 0!)
            send_msg(proc, {
                "jsonrpc": "2.0",
                "id": 7,
                "method": "textDocument/definition",
                "params": {"textDocument": {"uri": main_uri}, "position": {"line": 17, "character": 16}},
            })
            def_ext = recv_msg(proc)
            assert def_ext["result"]["uri"].endswith("/helper.lm"), f"bad cross-file uri: {def_ext}"
            assert def_ext["result"]["range"]["start"]["line"] == 0

            # 7. documentSymbol
            send_msg(proc, {
                "jsonrpc": "2.0",
                "id": 8,
                "method": "textDocument/documentSymbol",
                "params": {"textDocument": {"uri": main_uri}},
            })
            syms = recv_msg(proc)["result"]
            sym_names = {s["name"]: s["kind"] for s in syms}
            assert sym_names.get("addPt") == 12
            assert sym_names.get("main") == 12
            assert sym_names.get("Point") == 23
            assert sym_names.get("Color") == 10

            # 8. Completion: general + dot-triggered (`pts.` on line 15, col 8)
            send_msg(proc, {
                "jsonrpc": "2.0",
                "id": 9,
                "method": "textDocument/completion",
                "params": {"textDocument": {"uri": main_uri}, "position": {"line": 19, "character": 4}},
            })
            comp = recv_msg(proc)["result"]
            comp_labels = {c["label"] for c in comp}
            assert {"addPt", "Point", "Color", "println", "Vec"}.issubset(comp_labels)

            send_msg(proc, {
                "jsonrpc": "2.0",
                "id": 10,
                "method": "textDocument/completion",
                "params": {"textDocument": {"uri": main_uri}, "position": {"line": 15, "character": 8}},
            })
            dot_comp = recv_msg(proc)["result"]
            dot_labels = {c["label"] for c in dot_comp}
            assert {"push", "pop", "map", "filter", "x", "y"}.issubset(dot_labels), f"bad dot comp: {dot_labels}"

            # 9. Formatting
            send_msg(proc, {
                "jsonrpc": "2.0",
                "id": "fmt-1",
                "method": "textDocument/formatting",
                "params": {"textDocument": {"uri": main_uri}, "options": {"tabSize": 4, "insertSpaces": True}},
            })
            fmt_resp = recv_msg(proc)
            assert fmt_resp["id"] == "fmt-1"
            edits = fmt_resp["result"]
            assert len(edits) == 1
            assert "let ugly = d + 1;" in edits[0]["newText"], f"not formatted: {edits[0]['newText']!r}"

            # 10. Unknown method returns -32601
            send_msg(proc, {"jsonrpc": "2.0", "id": 11, "method": "luma/unknownMethod", "params": {}})
            unk = recv_msg(proc)
            assert unk["id"] == 11 and unk["error"]["code"] == -32601

            # Open documents use their own manifest, even when the editor runs
            # outside the workspace. Edits to the manifest must invalidate it.
            package = tmp_path / "lib"
            package.mkdir()
            (package / "luma.toml").write_text('[lib]\nentry = "api.lm"\n')
            (package / "api.lm").write_text("export function compute(): i64 { return 1; }\n")
            for version, name in [(3, "lib"), (4, "missing"), (5, "lib")]:
                (tmp_path / "luma.toml").write_text(
                    f'[dependencies]\ncalc = {{ path = "{name}" }}\n')
                send_msg(proc, {
                    "jsonrpc": "2.0", "method": "textDocument/didChange",
                    "params": {
                        "textDocument": {"uri": main_uri, "version": version},
                        "contentChanges": [{"text": 'import { compute } from "calc";\nprintln(compute());'}],
                    },
                })
                problems = recv_msg(proc)["params"]["diagnostics"]
                assert bool(problems) == (name == "missing"), problems

            # 11. didClose clears diagnostics
            send_msg(proc, {
                "jsonrpc": "2.0",
                "method": "textDocument/didClose",
                "params": {"textDocument": {"uri": main_uri}},
            })
            close_diag = recv_msg(proc)
            assert close_diag["method"] == "textDocument/publishDiagnostics"
            assert close_diag["params"]["diagnostics"] == []

            # 12. shutdown + exit
            send_msg(proc, {"jsonrpc": "2.0", "id": 99, "method": "shutdown", "params": None})
            sh_resp = recv_msg(proc)
            assert sh_resp["id"] == 99 and sh_resp["result"] is None
            send_msg(proc, {"jsonrpc": "2.0", "method": "exit"})
            rc = proc.wait(timeout=5)
            assert rc == 0, f"expected exit code 0 after shutdown+exit, got {rc}"
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()

    print("PASS built-in `luma lsp` passed all 12 LSP 3.17 protocol checks (diagnostics, hover, definition, cross-file def, documentSymbol, completion, formatting, shutdown/exit)!")


if __name__ == "__main__":
    main()
