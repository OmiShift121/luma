"""Exercise the kernel example audit with real Luma and GNU as objects."""

import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from check_object import LIMIT, check


HERE = Path(__file__).resolve().parent
LUMA = os.environ.get("LUMA", HERE.parents[1] / "build/luma")
BODY = "push rbx; call recordTotal; pop rbx; ret"


class AccountingABI(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.obj = Path(tmp.name) / "component.o"

    def assemble(self, body, alignment=4, stack_flags=""):
        source = f"""
            .intel_syntax noprefix
            .text
            .p2align {alignment}
            .globl accountBytes
            .type accountBytes, @function
        accountBytes:
            {body}
            .section .note.GNU-stack,"{stack_flags}",@progbits
        """
        subprocess.run(["as", "--64", "-o", self.obj, "-"], input=source, text=True, check=True)
        return self.obj

    def test_component(self):
        subprocess.run([LUMA, "build", "--release", "--target", "linux-kernel",
                        HERE / "component.lm", "-o", self.obj], check=True)
        self.assertLessEqual(check(self.obj), LIMIT)

    def test_stack_paths(self):
        # Mutually exclusive frames must not be added together.
        obj = self.assemble(f"""
            test rdi,rdi
            jz 1f
            sub rsp, 240
            add rsp, 240
            ret
        1:  sub rsp, 224
            mov [rsp+8], rax
            add rsp, 224
            {BODY}
        """)
        self.assertEqual(check(obj), 240)
        obj = self.assemble("sub rsp,248; call recordTotal; add rsp,248; ret")
        self.assertEqual(check(obj), 256)

    def test_reject(self):
        cases = [
            ("unexpected global symbols", "call malloc; " + BODY),
            ("unexpected local call", "call 1f; " + BODY + "; 1: ret"),
            ("indirect call", "call rax; " + BODY),
            ("unexpected relocation", BODY.replace("recordTotal", "recordTotal+8")),
            ("unexpected relocation sites", "movabs rax, OFFSET recordTotal-4; " + BODY),
            ("unsupported instruction", "syscall; " + BODY),
            ("unsupported instruction", "pxor xmm0,xmm0; " + BODY),
            ("red-zone access", "mov rax,[rsp-8]; " + BODY),
            ("unsupported register or memory", "mov rax,rsp; " + BODY),
            ("access outside local stack", "push rbx; mov [rsp],rax; pop rbx; " + BODY),
            ("unsaved write", "xor r12d,r12d; " + BODY),
            ("reachable callback", "ret; " + BODY),
            ("mismatched pop", BODY.replace("pop rbx", "pop r12")),
            ("unbalanced return", BODY.replace("pop rbx;", "")),
            ("callback stack alignment",
             "test rdi,rdi; je 1f; push rbx; 1: call recordTotal; pop rbx; ret"),
            ("exceeds 256", "sub rsp,256; " + BODY),
            ("dynamic stack", "sub rsp,rax; " + BODY),
            ("unsupported branch", "1: test rdi,rdi; jne 1b; " + BODY),
        ]
        for message, body in cases:
            with self.subTest(body=body):
                obj = self.assemble(body)
                with self.assertRaisesRegex(SystemExit, message):
                    check(obj)

    def test_sections(self):
        with self.assertRaisesRegex(SystemExit, "16-byte alignment"):
            check(self.assemble(BODY, alignment=3))
        with self.assertRaisesRegex(SystemExit, "only executable section"):
            check(self.assemble(BODY, stack_flags="x"))


if __name__ == "__main__":
    unittest.main()
