// testio: a UEFI test program's output and result under QEMU. Output goes
// to COM1 as it is (the firmware's console would wrap lines and add
// terminal codes), and the result leaves QEMU through its isa-debug-exit
// device (-device isa-debug-exit,iobase=0xf4): exit status 1 passes, 3
// fails.
import std.uefi;

export c fn testioWrite(i32 fd, *u8 buf, int n) : int unsafe {
    var i = 0;
    while i < n {
        while (int(uefi.inb(1021)) & 32) == 0 { uefi.pause(); }
        uefi.outb(1016, buf[i]);
        i += 1;
    }
    n
}

export c fn testioExit(i32 code) unsafe {
    finish(code == i32(0));
}

// begin sends output to COM1 and makes a panic or exit end QEMU.
fn begin() unsafe {
    uefi.setWriteHook(core.fnAddr(testioWrite));
    uefi.setExitHook(core.fnAddr(testioExit));
}

// finish ends QEMU: passed (exit status 1) or failed (3).
fn finish(bool passed) : never unsafe {
    flushStdout();
    uefi.outb(244, passed ? u8(0) : u8(1));
    loop { uefi.hlt(); }
}
