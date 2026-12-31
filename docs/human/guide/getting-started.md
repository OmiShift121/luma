# Getting started with Luma

You can run a single `.lm` file or create a project with a build configuration and tests. Both use the same compiler.

## 1. Build the compiler

To try the released compiler without building it, follow the
[download instructions](../../../tools/toolchain/). They verify the
release against the checksums in this checkout. For the latest features
and the `./build/luma` commands below, build from source.

Build requirements depend on your system.

- **Linux x86_64** requires Make and GNU binutils (`as` and `ld`).
- **macOS** requires the Xcode Command Line Tools. On Apple Silicon, the compiler runs under Rosetta and generates ARM64 executables by default.
- **Windows x64** requires Make, GNU binutils and GCC in the MSYS2 UCRT64 shell.

Run the following command from the repository root.

```bash
make
```
Make writes the compiler to `build/luma` on Linux and macOS or `build/luma.exe` on Windows. Run `./build/luma --version` to check the build.

`./build/luma targets native` prints the default output target. On Apple
Silicon it should print `macos-arm64`, even though the full compiler is
an Intel executable. To try a compiler that itself runs natively on Apple
Silicon, run `make selfhost` and then `./build/dist/luma-macos-arm64 --version`.
This [bootstrap compiler](../../ai/parts/cli.md#host-differences) supports
a smaller subset of Luma. Both builds remain available.

## 2. Run a file

Save this program as `hello.lm`.

```ts
const name = "Luma";
const answer = 21 * 2;
print("Hello from ");
println(name);
println(answer);
```

Run it from the directory where you saved it.

```bash
./build/luma hello.lm
```

The program prints `Hello from Luma` and then `42`.

## 3. Create a project

Choose a directory that doesn't exist yet. `luma new apps/my_app` creates
`my_app` inside an existing `apps` directory. Running `luma new` again on
the same path leaves the project untouched.

```bash
./build/luma new my_app
cd my_app
../build/luma build            # builds build/debug/my_app
../build/luma build --release  # builds build/release/my_app
../build/luma run              # compiles & executes
../build/luma test             # runs tests/basic.lm
```

New desktop projects use `target = "native"` in `luma.toml`. On Windows
x64 that builds `my_app.exe`. An older `target = "x86_64"` selects Linux
even on Windows. Use `luma run --target native` to override it once, or
change the setting to `native` to share the project across systems.

Run `luma targets list` to see available formats. In a standalone project
on Linux x86-64, run `luma build --release --all-targets` to create six
desktop executables in `build/release`. Look for names such as
`my_app-linux-arm64` and `my_app-windows-x86_64.exe`. Test each on its
intended system. Projects that link native libraries need separate
[target builds](../../ai/parts/cli.md).

To share one executable from a Linux x86-64 project, install GNU tar
and run `luma package`. For example, in `examples/healthcheck` it creates
`build/release/healthcheck.tar`. The archive contains the executable.
Supply your own configuration and any native dependencies. See the
[packaging guide](../../ai/parts/cli.md#package-a-desktop-executable).

For a single file, `luma build hello.lm` produces `a.exe` on Windows.

### Start a local HTTP server

From the compiler repository, use the full build from `main` to create
a project in a new directory. The template writes the routes and pins
the [HTTP package](https://github.com/luma-lang/library/tree/main/network/http)
in `luma.toml`. Creating the project works offline. The first install
needs Git and a network connection.

```sh
./build/luma new api --template http
cd api
../build/luma install
../build/luma test
../build/luma run
```

In a second terminal, try the three routes.

```sh
curl http://127.0.0.1:8080/
curl http://127.0.0.1:8080/health
curl --data 'Hello' http://127.0.0.1:8080/echo
```

Stop the server with Ctrl+C. Change the port or add routes in `src/main.lm`
and run it again. The server handles one connection at a time on loopback.
Commit `luma.toml` and `luma.lock` so others can run `luma install --locked`.

On the 0.10.11 release, use `luma new api`, enter `api` and run
`luma install http`. Copy the [example handler](https://github.com/luma-lang/library/tree/main/network/http#try-it)
into `src/main.lm` and start it with `luma run`.

### Share a library between projects

The full compiler supports local packages. From `my_app` in the example above, create a library next to the app and register it.

```sh
../build/luma new ../geometry --template lib
../build/luma install --path ../geometry
```

Replace `src/main.lm` in the app with the following code.

```ts
import { lumaAdd } from "geometry";
println(lumaAdd(20, 22));
```

Run `../build/luma run` to print `42`. The app compiles the library from its directory each time. See [local dependencies](https://luma.mindhas403.dev/learn/libraries/#local) for custom entry files and aliases.

With Git installed, try `luma install sqlite` in your project. Luma looks up the default release in its library catalog. To choose a particular version, use `luma install sqlite@0.1.0`. See the [SQLite installation guide](https://github.com/luma-lang/library/tree/main/database/sqlite#installation) for the Linux requirements and native library settings.

To use a team repository, run `luma install --git URL --branch main` inside your app. You can also pick a tag with `--tag TAG` or a full 40-digit commit with `--rev COMMIT`. Add `--subdir DIR` if the library lives below the repository root. Luma saves the exact commit. Commit both `luma.toml` and `luma.lock`. Teammates can then run `luma install --locked` before building. See [Git dependencies](../../ai/parts/modules.md#git-dependencies) for a working example.

## 4. Loops (`for` & `while`)
Luma supports both **range `for .. of` loops** and **classic TypeScript `for` loops** with `++`, `--`, `+=`, `-=`, `*=`, `/=`, `break`, and `continue`:
```ts
// Safe range loop (0..10 exclusive, 1..=5 inclusive)
for (const i of 0..10) {
    println(i);
}

// Classic TypeScript for loop
for (let i = 0; i < 10; i += 2) {
    println(i);
}
```

## 5. Multi-Core by Default
When it can prove it is safe, Luma automatically runs pure loops (a `for .. of` that only adds into one accumulator) and pure divide-and-conquer recursion on several CPU cores. Results are identical either way. To disable it:
- **CLI**: `luma build --single-core` or `luma script.lm --single-core`
- **In code**: add `@singleCore` at the top of your `.lm` file.

## 6. Numbers and Arrays
```ts
const small: u8 = 200;        // 0..255
println(u8.MAX);              // 255
const wrapped = small +% 100; // 44: wrapping on purpose
const capped = small +| 100;  // 255: saturating

let scores: i64[3] = [70, 85, 92];
scores[0] += 5;
for (const s of scores) { println(s); }
println(scores.len());
```

On x86_64, ARM64 and RISC-V 64, import the math module for hardware square roots and floating-point absolute values.

```ts
import * as math from "math";

function main() {
    const dx = -3.0;
    const dy = 4.0;
    println(math.abs(dx));
    println(math.sqrt(dx * dx + dy * dy));
}
```

The program prints `3` and `5`. Both functions preserve `f32` or `f64` precision.

## 7. Runtime Errors
By default, integer overflow and out-of-bounds access stop the program with exit code 101. The message includes the file, line and column.

```
error: integer overflow at main.lm:4:22
error: index out of bounds (index 5, length 3) at main.lm:9:13
```
