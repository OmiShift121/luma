LUMA ?= ../../build/luma
QEMU ?= qemu-system-x86_64
BUILD ?= build
IMAGE = $(BUILD)/mini.img
TEST_IMAGES = $(addprefix $(BUILD)/test-,EMPTY.img RESERVED.img UD.img GP.img PF.img)
BOOT = $(QEMU) -snapshot -drive format=raw,if=ide,file="$(IMAGE)" -boot c -no-reboot

.PHONY: all run serial test
all: $(IMAGE)

$(BUILD):
	mkdir -p "$@"

$(BUILD)/mini.o: boot.s | $(BUILD)
	$(AS) --64 -o "$@" "$<"

$(BUILD)/kernel.o: src/main.lm src/pages.lm $(LUMA) | $(BUILD)
	"$(LUMA)" build --target linux-kernel --release "$<" -o "$@"

$(BUILD)/test-%.o: boot.s | $(BUILD)
	$(AS) --64 --defsym TEST_$*=1 -o "$@" "$<"

$(BUILD)/%.img: $(BUILD)/%.o $(BUILD)/kernel.o image.ld
	$(LD) -T image.ld -o "$@" "$<" "$(BUILD)/kernel.o"
	truncate -s 1M "$@"

run: $(IMAGE)
	$(BOOT) -serial stdio

serial: $(IMAGE)
	$(BOOT) -display none -serial mon:stdio

test: $(IMAGE) $(TEST_IMAGES)
	timeout 30s python3 boot_test.py "$(QEMU)" $(foreach image,$^,"$(image)")
