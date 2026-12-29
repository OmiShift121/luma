# `std/sync` — Default Multi-Core Concurrency Layer

Luma enables multi-core compilation and target execution by default.
On multi-core OS/SMP targets, `std/sync` provides lock-free atomics, OS thread spawning, mutexes, and bounded MPMC message channels across:
- **Linux x86_64 & ARM64**: zero-libc `clone` + `futex` syscalls
- **macOS ARM64**: zero-libc Mach `thread_create_running` / `thread_terminate` (`mach_msg2_trap`) + `__ulock_wait` / `__ulock_wake`
- **macOS x86_64**: `libSystem` `_pthread_create` / `_pthread_join` (dyld bind) + `__ulock_wait` / `__ulock_wake`
- **Windows x86_64 & ARM64**: direct `kernel32.dll` IAT calls (`CreateThread`, `CreateEventA`, `SetEvent`, `ResetEvent`, `WaitForSingleObject`, `VirtualAlloc`/`VirtualFree`)

Opt out cleanly anytime with `@singleCore` in source or `--single-core` on the CLI — `std/sync` is omitted completely on single-core MCUs, MBR boot sectors, and freestanding early-boot code.
