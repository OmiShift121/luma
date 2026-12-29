# Is the worker still running?

A worker writes a counter after each job. It started at 7 and now reads 12.
Five jobs finished, unless the worker restarted in between. Build a little
command that catches that case, then reuse its reporting code in a second app.

[API and package lookup](reference.md) · [Service, chat and kernel exercises](projects.md)

## Set up a practice directory

These instructions use the full compiler on Linux x86-64. Install
[the build tools](../guide/getting-started.md#1-build-the-compiler) and Python
3.9 or later. Start in the repository root. Keep the same shell throughout.

```sh
make
export PATH="$PWD/build:$PATH"
export LESSONS="$(mktemp -d)/practice"
python3 examples/learn/check.py --prepare "$LESSONS"
cd "$LESSONS"
```

You now have editable copies of the [lesson files](../../../examples/learn/)
and three project exercises. Everything in the first five lessons runs
offline. You can make another copy by choosing a fresh directory.

## 1. Run a script

Open [first.lm](../../../examples/learn/first.lm) in your practice directory.
The two counters are integers. Luma infers their type from their values.

```sh
luma first.lm
```

The output is `2`. Try adding `after += 1;` just above `println`. Now run
`luma check first.lm`. Look for `E0201`. The first location shows the
assignment. The second shows where you made `after` immutable.

**Fix it.** Change `const after = 9;` to `let after = 9;`. Leave `before`
as a constant. Run the file again. You should see `3`.

## 2. Check each reading

Enter the [report project](../../../examples/learn/report/). Its
`src/main.lm` file is the entry point. `--` passes the remaining arguments
to the program.

```sh
cd "$LESSONS/report"
luma check
luma run -- 7 9 9 12
```

```text
jobs=5
on pace
```

Read [collect](../../../examples/learn/report/src/main.lm). It skips the
program name at argument zero. For each remaining string, `i64.parse`
returns either `ok(n)` or `err(reason)`. The `switch` appends valid numbers
to a growable `Vec<i64>`. A bad value ends the function with an error.
In `main`, the `?` after `collect()` sends that error to `catch`, which
prints it and exits with status 2.

**Try it.** Compare `luma run -- 7 2 11` with `luma run -- 7 oops 11`.
Both commands exit with status 2. Which one makes it to the calculation?

**Answer.** The first prints `counter reset`. Follow the import
`"./readings"` to [completed](../../../examples/learn/report/src/readings.lm).
It compares each pair of adjacent readings and spots the drop to 2. Only
checking the first and last values would report four jobs. The second prints
`invalid reading: oops` while collecting the inputs.

## 3. Follow the lifetime of the readings

`collect` owns the vector. It passes `completed` a read-only view of its
elements. That view is a slice. The function can inspect its length and
index the elements. It returns an integer or an error string. Neither
depends on the vector's storage after `collect` returns.

**Try it.** In `report/src/readings.lm`, insert `samples[0] = 0;` just above
the loop. Run `luma check`. The diagnostic is `E0201` again, this time
because the parameter is a `readonly i64[]`. Delete your added line and
check again. Changing a reading would change what the worker reported.

Run `luma run -- 7 7`. Two equal readings pass validation. The report
prints `jobs=0` and `stalled`. A single reading prints
`need at least two readings` because there is no pair to compare.

## 4. Write a regression test

Run `luma test` in `report`. The [three existing tests](../../../examples/learn/report/tests/basic.lm)
cover a threshold, a restart and two status labels. Add a fourth test
that checks the actual count when nothing changes.

**One solution** appends this function to `tests/basic.lm`.

```typescript
@test
function staysStill() {
    const samples = [7, 7];
    switch (completed(samples)) {
        case ok(n): assert(n == 0);
        case err(_): assert(false);
    }
}
```

Run `luma test` again. Look for `4 passed`. Build a release executable
and check a slow worker.

```sh
luma build --release
./build/release/report 7 8
```

It prints `jobs=1` and `slow`. The target in `main` is three jobs.

## 5. Reuse a package

`report/luma.toml` already lists a package called `pace`. Its
[entry file](../../../examples/learn/pace/src/main.lm) exports the
`status` function. Reuse that library in an application of your own.

```sh
cd "$LESSONS"
luma new viewer
cd viewer
```

Replace `viewer/src/main.lm` with these two lines.

```typescript
import { status } from "pace";
println(status(3, 3));
```

Run `luma check`. The import fails with `E0305` because this new project
doesn't declare the package. Install the local copy and run the program.

```sh
luma install --path ../pace
luma run
```

The result is `on pace`. Open `viewer/luma.toml` to see the relative path
under `[dependencies]`.

**Try it.** In `pace/src/main.lm`, change the final return value to
`"ready"`. Run `luma run` in `viewer` again. It prints `ready` without
another install. Both projects point to that file, so change it back to
`"on pace"` before retesting `report`.

## Moving from another language

| If you know | Look at | Try this in Luma |
| --- | --- | --- |
| C | Array parameters | A slice carries its length. Use `samples.len()` and keep the bounds checks. |
| Rust | Bindings and results | In this example `let` is mutable. `const` fixes a binding. Use `switch` to inspect `ok` and `err`. |
| Python | Scripts and lists | Run a single file with `luma first.lm`. Each element in `Vec<i64>` has the same integer type. |
| C# | Collections and exceptions | The vector owns its storage. The return type `Result<i64, str>` makes an error visible to the caller. Follow the `?` into the enclosing `catch`. |

Next, [fix a service, change chat history or edit a kernel](projects.md).
For the [local reference](reference.md), return to the repository root
and run `luma examples/learn/find.lm E0201`.
