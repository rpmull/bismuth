#!/usr/bin/env bash
# Boots an EFI application under QEMU with OVMF, headless, and prints what
# it writes to COM1:
#
#   tools/uefi/qemu-boot.sh app.efi [seconds] [qemu args...]
#
# The application is the removable-media boot file (EFI/BOOT/BOOTX64.EFI)
# of a FAT drive QEMU makes from a temporary folder. The exit status is
# QEMU's: an application that writes v to the isa-debug-exit port (0xf4)
# ends it with 2v + 1 (tests/uefi/testio.bi: 1 passed, 3 failed); 124 is
# a timeout. OVMF is looked for where Debian, Ubuntu and Fedora put it, or
# OVMF_CODE (and OVMF_VARS) name it. Without KVM, QEMU emulates the CPU:
# give it a minute.
set -euo pipefail
efi=$1
secs=${2:-120}
shift $(( $# < 2 ? $# : 2 ))
code=${OVMF_CODE:-}
vars=${OVMF_VARS:-}
if [ -z "$code" ]; then
  for c in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd /usr/share/edk2/ovmf/OVMF_CODE.fd /usr/share/qemu/OVMF.fd /usr/share/ovmf/OVMF.fd; do
    if [ -f "$c" ]; then code=$c; break; fi
  done
fi
[ -n "$code" ] || { echo "qemu-boot: no OVMF firmware found (set OVMF_CODE)" >&2; exit 2; }
if [ -z "$vars" ]; then
  for v in "${code/CODE/VARS}" /usr/share/OVMF/OVMF_VARS_4M.fd /usr/share/OVMF/OVMF_VARS.fd; do
    if [ -f "$v" ] && [ "$v" != "$code" ]; then vars=$v; break; fi
  done
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/esp/EFI/BOOT"
cp "$efi" "$work/esp/EFI/BOOT/BOOTX64.EFI"
flash=(-drive "if=pflash,format=raw,readonly=on,file=$code")
if [ -n "$vars" ]; then
  cp "$vars" "$work/vars.fd"
  flash+=(-drive "if=pflash,format=raw,file=$work/vars.fd")
else
  flash=(-bios "$code")
fi
accel=()
if [ -w /dev/kvm ]; then accel=(-accel kvm -cpu host); fi
set +e
timeout "$secs" qemu-system-x86_64 -machine q35 -m 512 -smp 2 "${accel[@]}" -display none -no-reboot \
  "${flash[@]}" -drive "format=raw,file=fat:rw:$work/esp" \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 -serial "file:$work/serial.log" -monitor none "$@"
rc=$?
set -e
cat "$work/serial.log" 2>/dev/null || true
exit $rc
