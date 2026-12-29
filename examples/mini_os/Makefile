LUMA ?= ../../build/luma
QEMU ?= qemu-system-x86_64
BUILD ?= build
IMAGE = $(BUILD)/mini.img
BOOT = $(QEMU) -snapshot -drive format=raw,if=ide,file="$(IMAGE)" -boot c -no-reboot

.PHONY: all run serial test
all: $(IMAGE)

$(BUILD):
	mkdir -p "$@"

$(BUILD)/boot.o: boot.s | $(BUILD)
	$(AS) --64 -o "$@" "$<"

$(BUILD)/kernel.o: src/main.lm src/pages.lm $(LUMA) | $(BUILD)
	"$(LUMA)" build --target linux-kernel --release "$<" -o "$@"

$(IMAGE): $(BUILD)/boot.o $(BUILD)/kernel.o image.ld
	$(LD) -T image.ld -o "$@" "$(BUILD)/boot.o" "$(BUILD)/kernel.o"
	truncate -s 1M "$@"

run: $(IMAGE)
	$(BOOT) -serial stdio

serial: $(IMAGE)
	$(BOOT) -display none -serial mon:stdio

test: $(IMAGE)
	timeout 20s python3 boot_test.py "$(QEMU)" "$(IMAGE)"
