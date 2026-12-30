#!/usr/bin/env bash
# Build in a disposable directory. The module is loaded only inside QEMU.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
luma=$(realpath "${LUMA:-$here/../../build/luma}")
archive=$(realpath "${1:?pass the path to linux-6.12.80.tar.xz}")
digest=c92591d896e79ecddbc3319136f0c2f855e832b397de7593f013ad7590a43e53
[[ $(sha256sum < "$archive" | cut -d ' ' -f1) == "$digest" ]] || {
    echo 'Expected the upstream linux-6.12.80.tar.xz archive' >&2
    exit 1
}
arch=${ARCH:-x86_64}
target=${TARGET:-linux-kernel-c}
cross=${CROSS_COMPILE:-}
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
config="$here/guest.config"
init_flags=()
case "$arch" in
    x86_64)
        target=${TARGET:-linux-kernel}
        qemu=(qemu-system-x86_64)
        image=arch/x86/boot/bzImage
        console=ttyS0 ;;
    arm|armeb)
        cross=${cross:-arm-linux-gnueabi-}
        qemu=(qemu-system-arm -machine virt -cpu cortex-a15)
        image=arch/arm/boot/zImage
        console=ttyAMA0
        init_flags=(-march=armv7-a -marm -mfloat-abi=soft)
        if [[ $arch == armeb ]]; then
            # Kbuild selects BE8 from the ARMv7 config. PID 1 needs the
            # same byte order and instruction encoding as the guest.
            arch=arm
            config="$work/guest.config"
            cp "$here/guest.config" "$config"
            echo CONFIG_CPU_BIG_ENDIAN=y >> "$config"
            init_flags+=(-mbig-endian -Wl,--be8)
        fi ;;
    arm64)
        cross=${cross:-aarch64-linux-gnu-}
        qemu=(qemu-system-aarch64 -machine virt -cpu cortex-a57)
        image=arch/arm64/boot/Image
        console=ttyAMA0 ;;
    riscv)
        cross=${cross:-riscv64-linux-gnu-}
        qemu=(qemu-system-riscv64 -machine virt)
        image=arch/riscv/boot/Image
        console=ttyS0
        init_flags=(-march=rv64imac_zicsr_zifencei -mabi=lp64) ;;
    *) echo 'Guest tests support ARCH=x86_64, arm, armeb, arm64 or riscv' >&2; exit 2 ;;
esac
if [[ $arch != x86_64 && $target == linux-kernel ]]; then
    echo 'Use TARGET=linux-kernel-c for cross-builds' >&2
    exit 2
fi

cd "$work"
tar -xf "$archive"
kernel="$work/linux-6.12.80"
case "$target" in
    linux-kernel)
        "$luma" build --target linux-kernel --release "$here/component.lm" -o component.o
        python3 "$here/check_object.py" component.o
        mv component.o component.o_shipped
        component=component.o_shipped ;;
    linux-kernel-c)
        "$luma" build --target linux-kernel-c --release "$here/component.lm" -o component.c
        component=component.c ;;
    *) echo 'Expected TARGET=linux-kernel or TARGET=linux-kernel-c' >&2; exit 1 ;;
esac
mkdir module "$kernel/drivers/luma"
for dest in module "$kernel/drivers/luma"; do
    cp "$here/adapter.c" "$dest/"
    cp "$here/Kbuild" "$dest/Makefile"
    cp "$component" "$dest/"
done
printf '\nobj-y += luma/\n' >> "$kernel/drivers/Makefile"
build=(make -C "$kernel" ARCH="$arch" CROSS_COMPILE="$cross" -j"${JOBS:-4}")
"${build[@]}" KCONFIG_ALLCONFIG="$config" allnoconfig
"${build[@]}" "${image##*/}" modules
if [[ $arch != x86_64 ]]; then
    "${build[@]}" headers_install INSTALL_HDR_PATH="$work/uapi"
    init_flags+=(-I"$work/uapi/include")
fi
"${build[@]}" M="$work/module" modules
"${cross}gcc" "${init_flags[@]}" -I"$kernel/tools/include/nolibc" -nostdlib -static -fno-stack-protector -fno-pie -Os \
    -o init "$here/init.c"
cat >list <<'LIST'
dir /dev 755 0 0
nod /dev/console 600 0 0 c 5 1
file /init init 755 0 0
file /luma_account.ko module/luma_account.ko 644 0 0
LIST
"$kernel/usr/gen_init_cpio" list >ramfs
timeout 60s "${qemu[@]}" -accel "${ACCEL:-tcg}" -no-reboot -display none \
    -monitor none -nic none -serial stdio -m 256M -kernel "$kernel/$image" \
    -initrd ramfs -append "console=$console panic=1" | tr -d '\r' | tee boot.log
grep -Fxq 'luma: built-in verified 4608 bytes' boot.log
test "$(grep -Fxc 'luma: module verified 4608 bytes' boot.log)" -eq 3
test "$(grep -Fxc 'luma: module unloaded' boot.log)" -eq 3
grep -Fxq 'luma: userspace verified three module cycles' boot.log
if grep -Eq 'Kernel panic|BUG:|WARNING:|Oops:' boot.log; then exit 1; fi
