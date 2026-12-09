// testio: an AArch64 UEFI test program's output and result under QEMU's
// virt machine (tools/uefi/qemu-boot-arm64.sh). Output goes straight to
// the PL011 UART at 0x09000000 (the firmware's console would wrap lines
// and add terminal codes); the result is a last line the boot script
// reads, then PSCI SYSTEM_OFF ends QEMU.
import std.uefi;

const UART = 0x09000000;
// UARTFR's TXFF: the transmit FIFO is full
const TXFF = 32;
// PSCI 0.2 SYSTEM_OFF; QEMU virt's conduit is HVC
const PSCI_SYSTEM_OFF = 0x84000008;

export c fn testioWrite(i32 fd, *u8 buf, int n) : int unsafe {
    let dr = core.bitcast<*u8>(UART);
    let fr = core.bitcast<*u8>(UART + 0x18);
    var i = 0;
    while i < n {
        while (int(uefi.mmioRead32(fr)) & TXFF) != 0 { uefi.pause(); }
        uefi.mmioWrite32(dr, u32(buf[i]));
        i += 1;
    }
    n
}

export c fn testioExit(i32 code) unsafe {
    finish(code == i32(0));
}

// begin sends output to the UART and makes a panic or exit end QEMU.
fn begin() unsafe {
    uefi.setWriteHook(core.fnAddr(testioWrite));
    uefi.setExitHook(core.fnAddr(testioExit));
}

// finish ends QEMU: the boot script reads the last line, passed or failed.
fn finish(bool passed) : never unsafe {
    print(passed ? "testio: pass" : "testio: fail");
    flushStdout();
    let r = uefi.hvc(u64(PSCI_SYSTEM_OFF), 0, 0, 0);
    loop { uefi.hlt(); }
}
