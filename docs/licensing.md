# Licensing and distribution

[NOTICE](../NOTICE) describes which license covers each part of Luma.
The [GPL text](../LICENSE) matches the [GNU version 3 document](https://www.gnu.org/licenses/gpl-3.0.txt) byte for byte. The
“or later” choice is in NOTICE and the compiler license identifiers.
The [original MIT text](../LICENSES/MIT.txt) includes both copyright notices.

## What the history establishes

The audit covered the 845 tracked files and all 387 commits reachable
from [92b1d8a](https://github.com/luma-lang/luma/commit/92b1d8aeaca567756205ce077ecbaf3fb53ca506).
The root commit `0c5dbcb` included the MIT license naming Popsuk
Klinmontha. Commit `b56b7e5` added Phapoom Saksri. The root license
was identical across the remaining history. [AUTHORS.md](../AUTHORS.md)
lists all five recorded author names. No assignment, contributor license
agreement or individual authorization for additional terms was found
in the tracked files or commit trailers.

The [MIT grant](https://opensource.org/license/mit) permits modification,
sublicensing and distribution with its notice intact. The combined
compiler is distributed under the GPL going forward. Recipients retain
the MIT rights they have in earlier code, including the right to fork
that code. The GPL applies to redistribution of a compiler incorporating
GPL-covered changes. A private modification does not require publication.

The history cannot establish who owned each submission, whether an
employer has rights or whether unmarked code originated elsewhere.
Before release, resolve any disputed provenance and confirm authority
for any material designated under [section 7](../ADDITIONAL_TERMS.md).
Do not assign new obligations to historical MIT contributions. No
historical author has been treated as consenting to additional terms.

## Component inventory

| Component | Scope and evidence |
| --- | --- |
| Compiler | `compiler/` and `compiler_selfhost/` form the compiler, including the integrated CLI, formatter and language server. The self-hosted package manifest identifies the compiler license. No separately vendored compiler library or prebuilt binary was found. |
| Runtime | The MIT scope follows the supplied code and data. It includes the x86-64 and ARM64 `*_blob.*` sources and byte tables, `rt_*.inc` helpers, 32-bit and RISC-V runtime routines, emitted firmware, startup and format stubs, kernel C helpers and equivalents in `compiler_selfhost/src/backend_*.lm` and `formats.lm`. The surrounding compiler implementation has a separate role. |
| Templates and libraries | The MIT grant includes `std/`, `templates/`, the literal starter files in `compiler/project/project.s` and `compiler_selfhost/src/main.lm`, and generated bindings. Packages installed into a project have their own licenses. |
| Linux examples | The original [adapter](../examples/linux_component/adapter.c) and [init](../examples/linux_component/init.c) notices use the [legacy GPL-2.0 identifier](https://spdx.org/licenses/GPL-2.0.html). See the [v2 text](../LICENSES/GPL-2.0-only.txt). Keep these files separate from the GPLv3 compiler. A compiler source archive includes the examples as independent works. |
| Example dependencies | The Git pins in the chat, health monitor and embedded HTTP project template (`e4ade82`, `1b74b58`, `e142f50`, `0d2638d` and `c477367`) each carry the library project's MIT license. Lumora is a separate MIT project. Native example dependencies such as GTK, GLib, libsoup and SQLite require their own distribution review if bundled. |
| Benchmark dependencies | The [Elysia lockfile](../bench/compare/http/elysia/package-lock.json) declares MIT for 17 packages and BSD-3-Clause for `ieee754`. They are used only for comparisons. [Race assets](../bench/race/assets.py) fetch Devicon and Outfit with their notices. Respect the separate marks and font terms when redistributing assets. The Calx and Blood benchmarks use separately installed compilers. Neither toolchain is bundled. |
| Build and test tools | Assemblers, linkers, Python, QEMU, platform SDKs and comparison toolchains run separately. Check the actual contents and notices before bundling third-party tools or SDK components. None is added to the compiler download by these workflows. |

The library, website, Lumora and editor extension repositories keep their
own licenses. The website's pinned reference and IBM Plex fonts have
separate notices. No license is inferred for the organization profile.

## Contributing code

Submit compiler changes under GPL-3.0-or-later. Supply any runtime
material copied into user output, including changes inside mixed files,
under MIT. Use MIT for standard library and starter code. Identify
imported code, its source and its license in the patch and keep notices.
If a contribution spans these boundaries, describe the portions in the
pull request so a reviewer can check them.

For new material under section 7, obtain the relevant rights holders'
authorization and add the [source notice](../ADDITIONAL_TERMS.md#scope)
to each affected file. Identify the portion it covers and record the
authorization with the change. A Git username, a merge or a general
license identifier alone does not supply that permission.

## Shipping a compiler

Provide the license texts, notices and complete corresponding source
alongside downloadable binaries. Include the build scripts, host
selection code and any local patches. For an online distribution, give
recipients equivalent access to source at no further charge. See
[GPL sections 4–7](https://opensource.org/license/gpl-3-0) for the
conditions, including other distribution methods and installation
information for applicable user products.

The release workflow builds from one commit and packages its tracked
source. Check that the archive builds and matches the binary revision.
Keep the source and notices available for as long as you offer the
binaries. Distributors of modified compilers must supply their own
matching source. A link to upstream alone cannot cover unpublished changes.
