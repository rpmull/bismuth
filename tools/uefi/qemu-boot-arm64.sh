#!/usr/bin/env bash
# Boots an AArch64 EFI application under QEMU's virt machine with AAVMF
# (edk2's ArmVirtQemu), headless, and prints what it writes to the PL011
# UART:
#
#   tools/uefi/qemu-boot-arm64.sh app.efi [seconds] [qemu args...]
#
# The application is the removable-media boot file (EFI/BOOT/BOOTAA64.EFI)
# of a FAT drive QEMU makes from a temporary folder; a ramfb device gives
# the firmware a linear framebuffer (GOP). The exit status matches
# qemu-boot.sh's: a program that prints "testio: pass" as its last line
# (tests/uefi_arm64/testio.bi) and powers off ends with 1, "testio: fail"
# with 3; 124 is a timeout. The firmware is looked for where Debian,
# Ubuntu and Fedora put it, or AAVMF_CODE (and AAVMF_VARS) name it.
# Without KVM on an arm64 host, QEMU emulates the CPU: give it a minute.
set -euo pipefail
efi=$1
secs=${2:-120}
shift $(( $# < 2 ? $# : 2 ))
code=${AAVMF_CODE:-}
vars=${AAVMF_VARS:-}
if [ -z "$code" ]; then
  for c in /usr/share/AAVMF/AAVMF_CODE.fd /usr/share/edk2/aarch64/QEMU_EFI-pflash.raw /usr/share/qemu-efi-aarch64/QEMU_EFI.fd /usr/share/edk2/aarch64/QEMU_EFI.fd; do
    if [ -f "$c" ]; then code=$c; break; fi
  done
fi
[ -n "$code" ] || { echo "qemu-boot-arm64: no AAVMF firmware found (set AAVMF_CODE)" >&2; exit 2; }
if [ -z "$vars" ]; then
  for v in "${code/CODE/VARS}" "${code/QEMU_EFI-pflash/vars-template-pflash}"; do
    if [ -f "$v" ] && [ "$v" != "$code" ]; then vars=$v; break; fi
  done
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/esp/EFI/BOOT"
cp "$efi" "$work/esp/EFI/BOOT/BOOTAA64.EFI"
if [ -n "$vars" ]; then
  cp "$vars" "$work/vars.fd"
  flash=(-drive "if=pflash,format=raw,readonly=on,file=$code" -drive "if=pflash,format=raw,file=$work/vars.fd")
else
  # a firmware image without a variable store (QEMU_EFI.fd) loads as the BIOS
  flash=(-bios "$code")
fi
accel=(-cpu cortex-a72)
if [ -w /dev/kvm ] && [ "$(uname -m)" = aarch64 ]; then accel=(-accel kvm -cpu host); fi
set +e
timeout "$secs" qemu-system-aarch64 -machine virt -m 512 -smp 2 "${accel[@]}" -display none -no-reboot \
  "${flash[@]}" -drive "if=virtio,format=raw,file=fat:rw:$work/esp" -device ramfb \
  -serial "file:$work/serial.log" -monitor none "$@"
rc=$?
set -e
log=$(tr -d '\r' < "$work/serial.log" 2>/dev/null || true)
last=$(printf '%s\n' "$log" | grep -E '^testio: (pass|fail)$' | tail -n 1 || true)
# the program's output, without the result line
printf '%s\n' "$log" | grep -vE '^testio: (pass|fail)$' || true
if [ "$rc" = 124 ]; then exit 124; fi
case $last in
  "testio: pass") exit 1 ;;
  "testio: fail") exit 3 ;;
esac
exit "$rc"
