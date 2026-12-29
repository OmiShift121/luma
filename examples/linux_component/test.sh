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
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
tar -xf "$archive"
kernel="$work/linux-6.12.80"
"$luma" build --target linux-kernel --release "$here/component.lm" -o component.o
python3 "$here/check_object.py" component.o
mkdir module "$kernel/drivers/luma"
for dest in module "$kernel/drivers/luma"; do
    cp "$here/adapter.c" "$dest/"
    cp "$here/Kbuild" "$dest/Makefile"
    cp component.o "$dest/component.o_shipped"
done
printf '\nobj-y += luma/\n' >> "$kernel/drivers/Makefile"
build=(make -C "$kernel" ARCH=x86_64 -j"${JOBS:-4}")
"${build[@]}" KCONFIG_ALLCONFIG="$here/guest.config" allnoconfig
"${build[@]}" bzImage modules
"${build[@]}" M="$work/module" modules
gcc -I"$kernel/tools/include/nolibc" -nostdlib -static -fno-stack-protector -fno-pie -Os \
    -o init "$here/init.c"
cat >list <<'LIST'
dir /dev 755 0 0
nod /dev/console 600 0 0 c 5 1
file /init init 755 0 0
file /luma_account.ko module/luma_account.ko 644 0 0
LIST
"$kernel/usr/gen_init_cpio" list >ramfs
timeout 60s qemu-system-x86_64 -accel "${ACCEL:-tcg}" -no-reboot -display none \
    -monitor none -nic none -serial stdio -m 192M -kernel "$kernel/arch/x86/boot/bzImage" \
    -initrd ramfs -append 'console=ttyS0 panic=1' | tr -d '\r' | tee boot.log
grep -Fxq 'luma: built-in verified 4608 bytes' boot.log
test "$(grep -Fxc 'luma: module verified 4608 bytes' boot.log)" -eq 3
test "$(grep -Fxc 'luma: module unloaded' boot.log)" -eq 3
grep -Fxq 'luma: userspace verified three module cycles' boot.log
if grep -Eq 'Kernel panic|BUG:|WARNING:|Oops:' boot.log; then exit 1; fi
