# Luma compiler build (GNU as + ld, static, no libc)

AS       := as
LD       := ld
ASFLAGS  := -64 -I .
LDFLAGS  := -nostdlib -static -z noexecstack --gc-sections

BUILD_DIR := build
OBJ_DIR   := $(BUILD_DIR)/obj
GEN_DIR   := $(BUILD_DIR)/gen
TARGET    ?= $(BUILD_DIR)/luma

HOST_OS      := $(shell uname -s)
HOST_ARCH    := $(shell uname -m)

# VERSION is the single source of truth for the compiler version.
LUMA_VERSION := $(strip $(shell cat VERSION))
LUMA_EDITION := 2026
VER_PARTS    := $(subst ., ,$(LUMA_VERSION))
VER_MAJOR    := $(word 1,$(VER_PARTS))
VER_MINOR    := $(word 2,$(VER_PARTS))
VER_PATCH    := $(word 3,$(VER_PARTS))
LUMA_COMMIT      := $(shell git rev-parse --short=7 HEAD 2>/dev/null)
LUMA_COMMIT_FULL := $(shell git rev-parse HEAD 2>/dev/null)
LUMA_BUILD_DATE  := $(shell date $(if $(SOURCE_DATE_EPOCH),-u -d @$(SOURCE_DATE_EPOCH)) +%F)

ASM_COMMON_SRCS := \
	compiler/entry/main.s \
	compiler/common/arena.s \
	compiler/common/str.s \
	compiler/diag/diagnostics.s \
	compiler/frontend/lexer.s \
	compiler/frontend/parser.s \
	compiler/frontend/modules.s \
	compiler/sema/sema.s \
	compiler/ir/opt.s \
	compiler/backend/targets.s \
	compiler/backend/kernel/codegen.s \
	compiler/backend/kernel/expr.s \
	compiler/backend/x86_64/codegen.s \
	compiler/backend/x86_32/codegen.s \
	compiler/backend/arm64/codegen.s \
	compiler/backend/arm64/win64_helpers.s \
	compiler/backend/arm32/codegen.s \
	compiler/backend/arm32/win_arm32.s \
	compiler/backend/formats/elf64.s \
	compiler/backend/formats/elf64_obj.s \
	compiler/backend/formats/elf32.s \
	compiler/backend/formats/macho64.s \
	compiler/backend/formats/uf2.s \
	compiler/backend/x86_16/mbr.s \
	compiler/backend/formats/flat.s \
	compiler/backend/arm/target.s \
	compiler/backend/arm/cortex_m.s \
	compiler/backend/riscv/target.s \
	compiler/backend/riscv/codegen.s \
	compiler/backend/riscv/rv32_codegen.s \
	compiler/backend/xtensa/target.s \
	compiler/backend/formats/pe32plus.s \
	compiler/backend/formats/pe32.s \
	compiler/project/project.s \
	compiler/project/packages.s \
	compiler/project/fmt.s \
	compiler/project/lsp.s

ifeq ($(HOST_OS),Darwin)
HOST_DARWIN  := 1
HOST_WIN64   := 0
HOST_FREEBSD := 0
NATIVE_ARM64 ?= $(if $(filter arm64,$(HOST_ARCH)),1,0)
ifeq ($(NATIVE_ARM64),1)
ASM_SRCS     := $(ASM_COMMON_SRCS)
else
ASM_SRCS     := $(ASM_COMMON_SRCS) compiler/common/sys_darwin.s
endif
VER_RO_SEC   := .section __TEXT,__const
else ifeq ($(HOST_OS)/$(HOST_ARCH),FreeBSD/amd64)
HOST_DARWIN  := 0
HOST_WIN64   := 0
HOST_FREEBSD := 1
NATIVE_ARM64 := 0
CC           ?= cc
ASM_SRCS     := $(ASM_COMMON_SRCS) compiler/common/sys_freebsd.s
VER_RO_SEC   := .section .rodata
else ifneq (,$(filter MINGW% MSYS% CYGWIN%,$(HOST_OS)))
HOST_DARWIN  := 0
HOST_WIN64   := 1
HOST_FREEBSD := 0
NATIVE_ARM64 := 0
CC           := gcc
TARGET       := $(BUILD_DIR)/luma.exe
ASM_SRCS     := $(ASM_COMMON_SRCS) compiler/common/sys_win64.s
VER_RO_SEC   := .section .rdata
else ifeq ($(HOST_OS)/$(HOST_ARCH),Linux/aarch64)
HOST_DARWIN  := 0
HOST_WIN64   := 0
HOST_FREEBSD := 0
NATIVE_ARM64 := 1
ASM_SRCS     := $(ASM_COMMON_SRCS)
VER_RO_SEC   := .section .rodata
else
HOST_DARWIN  := 0
HOST_WIN64   := 0
HOST_FREEBSD := 0
NATIVE_ARM64 := 0
ASM_SRCS     := $(ASM_COMMON_SRCS) compiler/common/sys.s compiler/entry/multicore.s
VER_RO_SEC   := .section .rodata
endif

ifeq ($(NATIVE_ARM64),1)
A64_OBJ_DIR  := $(OBJ_DIR)/arm64
ifeq ($(HOST_DARWIN),1)
A64_SYS_OBJ  := $(A64_OBJ_DIR)/compiler/common/sys_darwin_arm64.o
else
A64_SYS_OBJ  := $(A64_OBJ_DIR)/compiler/common/sys_linux_arm64.o
endif
OBJS := $(patsubst %.s,$(A64_OBJ_DIR)/%.o,$(ASM_SRCS)) $(A64_SYS_OBJ) $(A64_OBJ_DIR)/gen/version.o
else
OBJS := $(patsubst %.s,$(OBJ_DIR)/%.o,$(ASM_SRCS)) $(OBJ_DIR)/gen/version.o
endif

.PHONY: all clean test examples bench mbr-demo uefi-demo uefi-arm64-demo uefi-selftest uefi-arm64-selftest dist-compilers site site-deploy help FORCE

ifeq ($(HOST_OS),Darwin)

all: $(TARGET)

ifeq ($(NATIVE_ARM64),1)
$(TARGET): $(OBJS)
	@mkdir -p $(dir $@)
	clang -arch arm64 -Wl,-dead_strip -o $@ $(OBJS)
	@strip -x $@ 2>/dev/null || true
	@printf "Built %s (%s bytes, luma %s, native macOS ARM64)\n" "$@" "$$(stat -f%z $@)" "$(LUMA_VERSION)"

$(A64_OBJ_DIR)/gen/version.o: $(GEN_DIR)/version.s
	@mkdir -p $(dir $@)
	clang -arch arm64 -x assembler -c -I . -o $@ $<

$(A64_SYS_OBJ): compiler/common/sys_darwin_arm64.s
	@mkdir -p $(dir $@)
	clang -arch arm64 -x assembler -c -I . -o $@ $<

$(A64_OBJ_DIR)/%.o: %.s compiler/common/defs.inc $(GEN_DIR)/version.inc tools/x64_to_arm64.py
	@mkdir -p $(dir $@)
	@python3 tools/x64_to_arm64.py "$<" -o "$@.s" --root . --os darwin
	clang -arch arm64 -x assembler -c -I . -o "$@" "$@.s"
else
$(TARGET): $(OBJS)
	@mkdir -p $(dir $@)
	clang -arch x86_64 -Wl,-dead_strip -o $@ $(OBJS)
	@strip -x $@ 2>/dev/null || true
	@printf "Built %s (%s bytes, luma %s, macOS x86_64)\n" "$@" "$$(stat -f%z $@)" "$(LUMA_VERSION)"

$(OBJ_DIR)/gen/version.o: $(GEN_DIR)/version.s
	@mkdir -p $(dir $@)
	clang -arch x86_64 -x assembler -c -I . -o $@ $<

$(OBJ_DIR)/%.o: %.s compiler/common/defs.inc $(GEN_DIR)/version.inc tools/darwin-asm.awk
	@mkdir -p $(dir $@)
	@awk -f tools/darwin-asm.awk "$<" > "$@.s"
	clang -arch x86_64 -x assembler -c -I . -o "$@" "$@.s"
endif

$(GEN_DIR)/version.inc: VERSION Makefile
	@mkdir -p $(dir $@)
	@printf '.equ LUMA_VER_MAJOR, %s\n.equ LUMA_VER_MINOR, %s\n.equ LUMA_VER_PATCH, %s\n.equ LUMA_EDITION, %s\n.equ HOST_DARWIN, %s\n.equ HOST_WIN64, %s\n.equ HOST_ARM64, %s\n.equ HOST_FREEBSD, %s\n' \
		"$(VER_MAJOR)" "$(VER_MINOR)" "$(VER_PATCH)" "$(LUMA_EDITION)" "$(HOST_DARWIN)" "$(HOST_WIN64)" "$(NATIVE_ARM64)" "$(HOST_FREEBSD)" > $@

$(GEN_DIR)/version.s: FORCE
	@mkdir -p $(dir $@)
	@printf '%s\n.global g_luma_version_str\ng_luma_version_str: .asciz "%s"\n.global g_luma_edition_str\ng_luma_edition_str: .asciz "%s"\n.global g_luma_commit_str\ng_luma_commit_str: .asciz "%s"\n.global g_luma_commit_full_str\ng_luma_commit_full_str: .asciz "%s"\n.global g_luma_build_date_str\ng_luma_build_date_str: .asciz "%s"\n' \
		"$(VER_RO_SEC)" "$(LUMA_VERSION)" "$(LUMA_EDITION)" "$(LUMA_COMMIT)" "$(LUMA_COMMIT_FULL)" "$(LUMA_BUILD_DATE)" > $@.tmp
	@if [ -f $@ ] && [ "$$(cat $@.tmp)" = "$$(cat $@)" ]; then rm -f $@.tmp; else mv -f $@.tmp $@; fi

FORCE:

mbr-demo: $(TARGET)
	@mkdir -p $(BUILD_DIR)
	$(TARGET) build --target mbr examples/mbr_boot/src/main.lm -o $(BUILD_DIR)/mbr_boot.bin
	@printf "MBR image: %s (%s bytes)\n" "$(BUILD_DIR)/mbr_boot.bin" "$$(stat -f%z $(BUILD_DIR)/mbr_boot.bin)"

uefi-demo: $(TARGET)
	@mkdir -p $(BUILD_DIR)
	$(TARGET) build --target uefi examples/uefi_hello/src/main.lm -o $(BUILD_DIR)/uefi_hello.efi
	@printf "UEFI image: %s (%s bytes)\n" "$(BUILD_DIR)/uefi_hello.efi" "$$(stat -f%z $(BUILD_DIR)/uefi_hello.efi)"

uefi-arm64-demo: $(TARGET)
	@mkdir -p $(BUILD_DIR)
	$(TARGET) build --target uefi-arm64 examples/uefi_hello/src/main.lm -o $(BUILD_DIR)/uefi_hello_arm64.efi
	@printf "UEFI ARM64 image: %s (%s bytes)\n" "$(BUILD_DIR)/uefi_hello_arm64.efi" "$$(stat -f%z $(BUILD_DIR)/uefi_hello_arm64.efi)"

uefi-selftest: $(TARGET)
	@mkdir -p $(BUILD_DIR)
	$(TARGET) build --target uefi examples/uefi_selftest/src/main.lm -o $(BUILD_DIR)/uefi_selftest.efi
	@printf "UEFI selftest image: %s (%s bytes)\n" "$(BUILD_DIR)/uefi_selftest.efi" "$$(stat -f%z $(BUILD_DIR)/uefi_selftest.efi)"

uefi-arm64-selftest: $(TARGET)
	@mkdir -p $(BUILD_DIR)
	$(TARGET) build --target uefi-arm64 examples/uefi_selftest/src/main.lm -o $(BUILD_DIR)/uefi_selftest_arm64.efi
	@printf "UEFI ARM64 selftest image: %s (%s bytes)\n" "$(BUILD_DIR)/uefi_selftest_arm64.efi" "$$(stat -f%z $(BUILD_DIR)/uefi_selftest_arm64.efi)"

else ifeq ($(HOST_FREEBSD),1)

all: $(TARGET)

$(TARGET): $(OBJS)
	@mkdir -p $(dir $@)
	$(LD) $(LDFLAGS) -o $@ $(OBJS)
	@printf "Built %s (%s bytes, luma %s, native FreeBSD amd64)\n" "$@" "$$(stat -f%z $@)" "$(LUMA_VERSION)"

$(GEN_DIR)/version.inc: VERSION Makefile
	@mkdir -p $(dir $@)
	@printf '.equ LUMA_VER_MAJOR, %s\n.equ LUMA_VER_MINOR, %s\n.equ LUMA_VER_PATCH, %s\n.equ LUMA_EDITION, %s\n.equ HOST_DARWIN, %s\n.equ HOST_WIN64, %s\n.equ HOST_ARM64, %s\n.equ HOST_FREEBSD, %s\n' \
		"$(VER_MAJOR)" "$(VER_MINOR)" "$(VER_PATCH)" "$(LUMA_EDITION)" "$(HOST_DARWIN)" "$(HOST_WIN64)" "$(NATIVE_ARM64)" "$(HOST_FREEBSD)" > $@

$(GEN_DIR)/version.s: FORCE
	@mkdir -p $(dir $@)
	@printf '%s\n.global g_luma_version_str\ng_luma_version_str: .asciz "%s"\n.global g_luma_edition_str\ng_luma_edition_str: .asciz "%s"\n.global g_luma_commit_str\ng_luma_commit_str: .asciz "%s"\n.global g_luma_commit_full_str\ng_luma_commit_full_str: .asciz "%s"\n.global g_luma_build_date_str\ng_luma_build_date_str: .asciz "%s"\n' \
		"$(VER_RO_SEC)" "$(LUMA_VERSION)" "$(LUMA_EDITION)" "$(LUMA_COMMIT)" "$(LUMA_COMMIT_FULL)" "$(LUMA_BUILD_DATE)" > $@.tmp
	@if [ -f $@ ] && [ "$$(cat $@.tmp)" = "$$(cat $@)" ]; then rm -f $@.tmp; else mv -f $@.tmp $@; fi

FORCE:

$(OBJ_DIR)/gen/version.o: $(GEN_DIR)/version.s
	@mkdir -p $(dir $@)
	$(CC) -x assembler -c -I . -o $@ $<

$(OBJ_DIR)/%.o: %.s compiler/common/defs.inc $(GEN_DIR)/version.inc tools/darwin-asm.awk
	@mkdir -p $(dir $@)
	@awk -f tools/darwin-asm.awk "$<" > "$@.s"
	$(CC) -x assembler -c -I . -o "$@" "$@.s"

else ifeq ($(HOST_WIN64),1)

all: $(TARGET)

$(TARGET): $(OBJS)
	@mkdir -p $(dir $@)
	$(CC) -nostdlib -Wl,-e,mainCRTStartup -Wl,--gc-sections -o $@ $(OBJS) -lkernel32
	@printf "Built %s (%s bytes, luma %s, Windows x64)\n" "$@" "$$(stat -c%s $@)" "$(LUMA_VERSION)"

$(GEN_DIR)/version.inc: VERSION Makefile
	@mkdir -p $(dir $@)
	@printf '.equ LUMA_VER_MAJOR, %s\n.equ LUMA_VER_MINOR, %s\n.equ LUMA_VER_PATCH, %s\n.equ LUMA_EDITION, %s\n.equ HOST_DARWIN, %s\n.equ HOST_WIN64, %s\n.equ HOST_ARM64, %s\n.equ HOST_FREEBSD, %s\n' \
		"$(VER_MAJOR)" "$(VER_MINOR)" "$(VER_PATCH)" "$(LUMA_EDITION)" "$(HOST_DARWIN)" "$(HOST_WIN64)" "$(NATIVE_ARM64)" "$(HOST_FREEBSD)" > $@

$(GEN_DIR)/version.s: FORCE
	@mkdir -p $(dir $@)
	@printf '%s\n.global g_luma_version_str\ng_luma_version_str: .asciz "%s"\n.global g_luma_edition_str\ng_luma_edition_str: .asciz "%s"\n.global g_luma_commit_str\ng_luma_commit_str: .asciz "%s"\n.global g_luma_commit_full_str\ng_luma_commit_full_str: .asciz "%s"\n.global g_luma_build_date_str\ng_luma_build_date_str: .asciz "%s"\n' \
		"$(VER_RO_SEC)" "$(LUMA_VERSION)" "$(LUMA_EDITION)" "$(LUMA_COMMIT)" "$(LUMA_COMMIT_FULL)" "$(LUMA_BUILD_DATE)" > $@.tmp
	@if [ -f $@ ] && [ "$$(cat $@.tmp)" = "$$(cat $@)" ]; then rm -f $@.tmp; else mv -f $@.tmp $@; fi

FORCE:

$(OBJ_DIR)/gen/version.o: $(GEN_DIR)/version.s
	@mkdir -p $(dir $@)
	$(AS) $(ASFLAGS) -o $@ $<

$(OBJ_DIR)/%.o: %.s compiler/common/defs.inc $(GEN_DIR)/version.inc
	@mkdir -p $(dir $@)
	$(AS) $(ASFLAGS) -o $@ $<

else ifeq ($(HOST_OS)/$(HOST_ARCH),Linux/aarch64)

all: $(TARGET)

$(TARGET): $(OBJS)
	@mkdir -p $(dir $@)
	$(LD) $(LDFLAGS) -o $@ $(OBJS)
	@printf "Built %s (%s bytes, luma %s, native Linux ARM64)\n" "$@" "$$(stat -c%s $@)" "$(LUMA_VERSION)"

$(GEN_DIR)/version.inc: VERSION Makefile
	@mkdir -p $(dir $@)
	@printf '.equ LUMA_VER_MAJOR, %s\n.equ LUMA_VER_MINOR, %s\n.equ LUMA_VER_PATCH, %s\n.equ LUMA_EDITION, %s\n.equ HOST_DARWIN, %s\n.equ HOST_WIN64, %s\n.equ HOST_ARM64, %s\n.equ HOST_FREEBSD, %s\n' \
		"$(VER_MAJOR)" "$(VER_MINOR)" "$(VER_PATCH)" "$(LUMA_EDITION)" "$(HOST_DARWIN)" "$(HOST_WIN64)" "$(NATIVE_ARM64)" "$(HOST_FREEBSD)" > $@

$(GEN_DIR)/version.s: FORCE
	@mkdir -p $(dir $@)
	@printf '%s\n.global g_luma_version_str\ng_luma_version_str: .asciz "%s"\n.global g_luma_edition_str\ng_luma_edition_str: .asciz "%s"\n.global g_luma_commit_str\ng_luma_commit_str: .asciz "%s"\n.global g_luma_commit_full_str\ng_luma_commit_full_str: .asciz "%s"\n.global g_luma_build_date_str\ng_luma_build_date_str: .asciz "%s"\n' \
		"$(VER_RO_SEC)" "$(LUMA_VERSION)" "$(LUMA_EDITION)" "$(LUMA_COMMIT)" "$(LUMA_COMMIT_FULL)" "$(LUMA_BUILD_DATE)" > $@.tmp
	@if [ -f $@ ] && [ "$$(cat $@.tmp)" = "$$(cat $@)" ]; then rm -f $@.tmp; else mv -f $@.tmp $@; fi

FORCE:

$(A64_OBJ_DIR)/gen/version.o: $(GEN_DIR)/version.s
	@mkdir -p $(dir $@)
	$(AS) -I . -o $@ $<

$(A64_SYS_OBJ): compiler/common/sys_linux_arm64.s
	@mkdir -p $(dir $@)
	$(AS) -I . -o $@ $<

$(A64_OBJ_DIR)/%.o: %.s compiler/common/defs.inc $(GEN_DIR)/version.inc tools/x64_to_arm64.py
	@mkdir -p $(dir $@)
	@python3 tools/x64_to_arm64.py "$<" -o "$@.s" --root . --os linux
	$(AS) -I . -o "$@" "$@.s"

test: $(TARGET)
	@LUMA="$(CURDIR)/$(TARGET)" bash tests/run_tests.sh

bench: $(TARGET)
	@LUMA="$(CURDIR)/$(TARGET)" bash bench/run_bench.sh

else ifneq ($(HOST_OS)/$(HOST_ARCH),Linux/x86_64)

all:
	@echo "Host $(HOST_OS)/$(HOST_ARCH): use the native standalone compiler binary for your platform" >&2
	@echo "  build/dist/luma-<os>-<arch> (built with 'make dist-compilers')." >&2
	@echo "Supported native host binaries (12):" >&2
	@echo "  linux-x86_64, linux-arm64, linux-arm32, linux-x86, linux-riscv64, linux-riscv32," >&2
	@echo "  macos-arm64, macos-x86_64, windows-x86_64.exe, windows-x86.exe, windows-arm64.exe, windows-arm32.exe" >&2
	@exit 1

else

all: $(TARGET)

$(TARGET): $(OBJS)
	@mkdir -p $(dir $@)
	$(LD) $(LDFLAGS) -o $@ $(OBJS)
	@printf "Built %s (%s bytes, luma %s)\n" "$@" "$$(stat -c%s $@)" "$(LUMA_VERSION)"

$(GEN_DIR)/version.inc: VERSION Makefile
	@mkdir -p $(dir $@)
	@printf '.equ LUMA_VER_MAJOR, %s\n.equ LUMA_VER_MINOR, %s\n.equ LUMA_VER_PATCH, %s\n.equ LUMA_EDITION, %s\n.equ HOST_DARWIN, %s\n.equ HOST_WIN64, %s\n.equ HOST_ARM64, %s\n.equ HOST_FREEBSD, %s\n' \
		"$(VER_MAJOR)" "$(VER_MINOR)" "$(VER_PATCH)" "$(LUMA_EDITION)" "$(HOST_DARWIN)" "$(HOST_WIN64)" "$(NATIVE_ARM64)" "$(HOST_FREEBSD)" > $@

# Regenerated on every build but only rewritten when the version, commit or date changes.
$(GEN_DIR)/version.s: FORCE
	@mkdir -p $(dir $@)
	@printf '%s\n.global g_luma_version_str\ng_luma_version_str: .asciz "%s"\n.global g_luma_edition_str\ng_luma_edition_str: .asciz "%s"\n.global g_luma_commit_str\ng_luma_commit_str: .asciz "%s"\n.global g_luma_commit_full_str\ng_luma_commit_full_str: .asciz "%s"\n.global g_luma_build_date_str\ng_luma_build_date_str: .asciz "%s"\n' \
		"$(VER_RO_SEC)" "$(LUMA_VERSION)" "$(LUMA_EDITION)" "$(LUMA_COMMIT)" "$(LUMA_COMMIT_FULL)" "$(LUMA_BUILD_DATE)" > $@.tmp
	@if [ -f $@ ] && [ "$$(cat $@.tmp)" = "$$(cat $@)" ]; then rm -f $@.tmp; else mv -f $@.tmp $@; fi

FORCE:

$(OBJ_DIR)/gen/version.o: $(GEN_DIR)/version.s
	@mkdir -p $(dir $@)
	$(AS) $(ASFLAGS) -o $@ $<

$(OBJ_DIR)/%.o: %.s compiler/common/defs.inc $(GEN_DIR)/version.inc
	@mkdir -p $(dir $@)
	$(AS) $(ASFLAGS) -o $@ $<

test: $(TARGET)
	@LUMA="$(CURDIR)/$(TARGET)" bash tests/run_tests.sh

bench: $(TARGET)
	@LUMA="$(CURDIR)/$(TARGET)" bash bench/run_bench.sh

mbr-demo: $(TARGET)
	@mkdir -p $(BUILD_DIR)
	$(TARGET) build --target mbr examples/mbr_boot/src/main.lm -o $(BUILD_DIR)/mbr_boot.bin
	@printf "MBR image: %s (%s bytes)\n" "$(BUILD_DIR)/mbr_boot.bin" "$$(stat -c%s $(BUILD_DIR)/mbr_boot.bin)"

uefi-demo: $(TARGET)
	@mkdir -p $(BUILD_DIR)
	$(TARGET) build --target uefi examples/uefi_hello/src/main.lm -o $(BUILD_DIR)/uefi_hello.efi
	@printf "UEFI image: %s (%s bytes)\n" "$(BUILD_DIR)/uefi_hello.efi" "$$(stat -c%s $(BUILD_DIR)/uefi_hello.efi)"

uefi-arm64-demo: $(TARGET)
	@mkdir -p $(BUILD_DIR)
	$(TARGET) build --target uefi-arm64 examples/uefi_hello/src/main.lm -o $(BUILD_DIR)/uefi_hello_arm64.efi
	@printf "UEFI ARM64 image: %s (%s bytes)\n" "$(BUILD_DIR)/uefi_hello_arm64.efi" "$$(stat -c%s $(BUILD_DIR)/uefi_hello_arm64.efi)"

uefi-selftest: $(TARGET)
	@mkdir -p $(BUILD_DIR)
	$(TARGET) build --target uefi examples/uefi_selftest/src/main.lm -o $(BUILD_DIR)/uefi_selftest.efi
	@printf "UEFI selftest image: %s (%s bytes)\n" "$(BUILD_DIR)/uefi_selftest.efi" "$$(stat -c%s $(BUILD_DIR)/uefi_selftest.efi)"

uefi-arm64-selftest: $(TARGET)
	@mkdir -p $(BUILD_DIR)
	$(TARGET) build --target uefi-arm64 examples/uefi_selftest/src/main.lm -o $(BUILD_DIR)/uefi_selftest_arm64.efi
	@printf "UEFI ARM64 selftest image: %s (%s bytes)\n" "$(BUILD_DIR)/uefi_selftest_arm64.efi" "$$(stat -c%s $(BUILD_DIR)/uefi_selftest_arm64.efi)"

endif

# Rebuild the affected emitters when their assembly includes change.
$(OBJ_DIR)/compiler/frontend/parser.o: $(wildcard compiler/frontend/parser/*.inc)
$(OBJ_DIR)/compiler/sema/sema.o: $(wildcard compiler/sema/modules/*.inc)
$(OBJ_DIR)/compiler/backend/arm64/codegen.o: $(wildcard compiler/backend/arm64/*.inc) $(wildcard compiler/backend/arm64/modules/*.inc)
$(OBJ_DIR)/compiler/backend/x86_64/codegen.o: $(wildcard compiler/backend/x86_64/*.inc) $(wildcard compiler/backend/x86_64/modules/*.inc)
$(OBJ_DIR)/compiler/backend/riscv/codegen.o: $(wildcard compiler/backend/riscv/modules/*.inc)
$(OBJ_DIR)/compiler/backend/riscv/rv32_codegen.o: $(wildcard compiler/backend/riscv/rv32_modules/*.inc)
$(OBJ_DIR)/compiler/backend/x86_32/codegen.o: $(wildcard compiler/backend/x86_32/modules/*.inc)
$(OBJ_DIR)/compiler/backend/arm32/codegen.o: $(wildcard compiler/backend/arm32/modules/*.inc)
$(OBJ_DIR)/arm64/compiler/frontend/parser.o: $(wildcard compiler/frontend/parser/*.inc)
$(OBJ_DIR)/arm64/compiler/sema/sema.o: $(wildcard compiler/sema/modules/*.inc)
$(OBJ_DIR)/arm64/compiler/backend/arm64/codegen.o: $(wildcard compiler/backend/arm64/*.inc) $(wildcard compiler/backend/arm64/modules/*.inc)
$(OBJ_DIR)/arm64/compiler/backend/x86_64/codegen.o: $(wildcard compiler/backend/x86_64/*.inc) $(wildcard compiler/backend/x86_64/modules/*.inc)
$(OBJ_DIR)/arm64/compiler/backend/riscv/codegen.o: $(wildcard compiler/backend/riscv/modules/*.inc)
$(OBJ_DIR)/arm64/compiler/backend/riscv/rv32_codegen.o: $(wildcard compiler/backend/riscv/rv32_modules/*.inc)
$(OBJ_DIR)/arm64/compiler/backend/x86_32/codegen.o: $(wildcard compiler/backend/x86_32/modules/*.inc)
$(OBJ_DIR)/arm64/compiler/backend/arm32/codegen.o: $(wildcard compiler/backend/arm32/modules/*.inc)
$(OBJ_DIR)/arm64/compiler/project/packages.o: compiler/project/git.inc compiler/project/selectors.inc

PYTHON ?= python3
ifeq ($(HOST_WIN64),1)
PYTHON := python
endif

ifneq (,$(filter 1,$(HOST_WIN64) $(HOST_DARWIN)))
test: examples
	@$(PYTHON) tools/run_regressions.py --luma "$(TARGET)"

bench: $(TARGET)
	@$(PYTHON) bench/desktop.py --luma "$(TARGET)"
endif

examples: $(TARGET)
	@$(PYTHON) tools/run_examples.py --luma "$(TARGET)"

dist-compilers: $(TARGET)
	@LUMA="$(CURDIR)/$(TARGET)" bash tools/build_dist_compilers.sh

# Website development uses a sibling checkout. Deploy its pinned reference.
WEBSITE_DIR ?= ../luma-website

site site-deploy:
	@test -f "$(WEBSITE_DIR)/Makefile" || { echo "Clone https://github.com/luma-lang/website with --recurse-submodules into $(WEBSITE_DIR)" >&2; exit 1; }
	$(MAKE) -C "$(WEBSITE_DIR)" $@

$(OBJ_DIR)/compiler/project/packages.o: compiler/project/git.inc compiler/project/selectors.inc

clean:
	rm -rf $(BUILD_DIR) tests/.tmp

help:
	@echo "Luma build targets:"
	@echo "  make           Build the compiler (build/luma)"
	@echo "  make test      Run the test suite"
	@echo "  make bench     Benchmark compile speed and output binary size"
	@echo "  make mbr-demo  Compile the 512-byte bootable MBR example"
	@echo "  make uefi-demo Compile the PE32+ UEFI x86_64 (.efi) example"
	@echo "  make uefi-arm64-demo Compile the PE32+ UEFI AArch64 (.efi) example"
	@echo "  make uefi-selftest Compile the full UEFI x86_64 self-test (.efi) example"
	@echo "  make uefi-arm64-selftest Compile the full UEFI AArch64 self-test (.efi) example"
	@echo "  make dist-compilers  Build all 12 native host compiler binaries in build/dist/"
	@echo "  make site      Build the sibling website checkout"
	@echo "  make site-deploy  Build the site and upload it to the web server"
	@echo "  make clean     Remove build artifacts"
