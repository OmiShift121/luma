# Learn Luma

Start with [a worker counter](../../docs/human/learn/README.md).
Then try [three debugging exercises](../../docs/human/learn/projects.md).
Run the commands below from the repository root on Linux x86-64 with
the full compiler built by `make`.

```sh
./build/luma examples/learn/first.lm
./build/luma examples/learn/find.lm "local libraries"
python3 examples/learn/check.py --luma ./build/luma
```

The Python check runs the lessons and the guide's code snippets in
temporary directories. It checks the diagnostics, exact output, process
exit codes, package installation and [local reference](../../docs/human/learn/reference.md)
search. No network connection is needed.

With GTK 3 development files, pkg-config, a C compiler, Xvfb, xauth,
GNU Make, binutils, coreutils and QEMU installed, the full check also
reproduces and fixes each project failure in scratch copies.

```sh
xvfb-run -a python3 examples/learn/check.py --luma ./build/luma --projects
```

Use `python3 examples/learn/check.py --prepare PATH` to keep a new set of
practice projects. Use a fresh directory so the tool can leave existing
work untouched.
