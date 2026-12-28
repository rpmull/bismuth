// Runtime pieces for UEFI (bic build --target uefi): a freestanding x86-64
// program with no C library and no operating system under it.
//
// The image runs in one of two ways:
//
//   - started by UEFI firmware, as an EFI application: the entry stub
//     (compiler/mpe/efi.bi) passes the image handle and the system table,
//     output goes to the firmware console, and the heap takes pages from
//     the boot services, until the program calls ExitBootServices
//     (std.uefi's exitBootServices), which ends both;
//   - started by some other loader (an operating system written in
//     Bismuth starting its own programs), which passes a table that is not
//     an EFI system table: there are no boot services. A table signed
//     "BIHOST01" (std.uefi's HostedTable) gives a first heap region and
//     hooks; otherwise the program gives the runtime what it needs through
//     std.uefi's hooks.
//
// Whatever started it, a program can install hooks (std.uefi): where
// output goes, where input comes from, how the program ends, the clock,
// and where the heap gets memory. Without a write hook and without boot
// services, output goes to the first serial port (COM1, 0x3f8) when the
// machine has one, and is dropped when it doesn't (AArch64 has no ports).
//
// The C library functions std calls (malloc, memcpy, strtod, ...) are
// defined here as export c fns, so the image imports nothing. There is
// one thread: the scheduler's tasks and std's thread pool are not
// available (cpuCount is 1), and locks are spin locks, so code running on
// several processors at once (a kernel's) may share the heap and output.

// ---------------------------------------------------------------- state

// efiCells holds the runtime's UEFI state (std.uefi reads and writes the
// same cells):
//   [0] image handle    [1] system table (EFI) or the loader's table
//   [2] 1 while the boot services can be called
//   [3] write hook      [4] read hook      [5] exit hook
//   [6] clock hook      [7] heap grow hook
//   [8] heap lock       [9] output lock    [10] the serial port is set up
//   [11] errno          [12] the clock's last reading (no clock hook)
//   [13] 1 when a hosted loader started the program
//   [14] the hosted loader's environment (envp), or 0
//   [15] 1 when the grow hook takes pages back (a hosted table's heap
//        size with its low bit set): efiFree gives back large blocks
fn efiCells() : *int unsafe { mem.cast<int>(core.static<[16]int>("rt.efi")) }

// EFI_SYSTEM_TABLE's signature, "IBI SYST"
const EFI_ST_SIGNATURE = 6076298535811760713;
// a hosted loader's table's, "BIHOST01" (std.uefi's HostedTable)
const EFI_HOSTED_SIGNATURE = 3544425623529736514;
type EfiReadHook = extern c fn(i32, *u8, int) : int;
type EfiExitHook = extern c fn(i32);
type EfiClockHook = extern c fn() : int;
type EfiGrowHook = extern c fn(int) : *u8;
// boot and runtime services, by the UEFI specification's names
type EfiWriteHook = extern c fn(i32, *u8, int) : int;
type EfiSetWatchdog = extern c fn(int, int, int, *u8) : int;
type EfiOutputString = extern c fn(*u8, *u16) : int;
type EfiExit = extern c fn(*u8, int, int, *u8) : int;
type EfiAllocatePages = extern c fn(int, int, int, *int) : int;
type EfiGetTime = extern c fn(*u8, *u8) : int;
type EfiStall = extern c fn(int) : int;

// the firmware's tables, read at an offset (8-byte fields)
fn efiField(*u8 base, int off) : *u8 unsafe { core.bitcast<*u8>(mem.cast<int>(mem.offset(base, off))[0]) }

fn efiBootServices() : *u8 unsafe { efiField(core.bitcast<*u8>(efiCells()[1]), 96) }

// efiBoot reports whether the firmware's boot services can still be called.
fn efiBoot() : bool unsafe { efiCells()[2] != 0 }

// sysInit takes the pair the entry stub passed as argv: [0] the image
// handle, [1] the table. argc and argv are then empty: an EFI application
// has no command line here.
fn sysInit() unsafe {
    let st = rtState();
    let pair = core.bitcast<*int>(st[1]);
    let c = efiCells();
    // std's C library calls (extern c fn malloc, ...) and the backend's own
    // (memcpy and memset for large copies) reach these by their C names,
    // which the compiler doesn't follow to the definitions: taking their
    // addresses keeps them in the image
    let keep = mem.cast<int>(core.static<[16]int>("rt.efikeep"));
    keep[0] = core.bitcast<int>(core.fnAddr(efiMemcpy));
    keep[1] = core.bitcast<int>(core.fnAddr(efiMemmove));
    keep[2] = core.bitcast<int>(core.fnAddr(efiMemset));
    keep[3] = core.bitcast<int>(core.fnAddr(efiMemcmp));
    keep[4] = core.bitcast<int>(core.fnAddr(efiStrlen));
    keep[5] = core.bitcast<int>(core.fnAddr(efiMalloc));
    keep[6] = core.bitcast<int>(core.fnAddr(efiCalloc));
    keep[7] = core.bitcast<int>(core.fnAddr(efiRealloc));
    keep[8] = core.bitcast<int>(core.fnAddr(efiFree));
    keep[9] = core.bitcast<int>(core.fnAddr(efiStrtod));
    keep[10] = core.bitcast<int>(core.fnAddr(efiStrtoll));
    keep[11] = core.bitcast<int>(core.fnAddr(efiGetenv));
    keep[12] = core.bitcast<int>(core.fnAddr(efiExit));
    keep[13] = core.bitcast<int>(core.fnAddr(efiAbort));
    keep[14] = core.bitcast<int>(core.fnAddr(efiMemchr));
    keep[15] = core.bitcast<int>(core.fnAddr(efiStrerror));
    osmTlsStart();
    st[0] = 0;
    st[1] = 0;
    if mem.isNull(mem.cast<u8>(pair)) { return; }
    c[0] = pair[0];
    c[1] = pair[1];
    let t = core.bitcast<*int>(pair[1]);
    if !mem.isNull(mem.cast<u8>(t)) && t[0] == EFI_HOSTED_SIGNATURE {
        // started by a loader that speaks this runtime's hosted protocol
        // (std.uefi's HostedTable): a heap to begin with, and hooks
        c[13] = 1;
        if (t[2] & 1) != 0 { c[15] = 1; }
        if t[2] > 1 { efiAddRegion(core.bitcast<*u8>(t[1]), t[2] & -2); }
        var k = 3;
        while k <= 7 {
            if t[k] != 0 { c[k] = t[k]; }
            k += 1;
        }
        // the command line and environment, as C's argc, argv and envp
        st[0] = t[9];
        st[1] = t[10];
        c[14] = t[11];
        return;
    }
    if !mem.isNull(mem.cast<u8>(t)) && t[0] == EFI_ST_SIGNATURE {
        c[2] = 1;
        // the firmware's watchdog resets the machine after 5 minutes in a
        // boot application: off, as an OS loader turns it off
        core.bitcast<EfiSetWatchdog>(efiField(efiBootServices(), 256))(0, 0, 0, mem.null<u8>());
    }
}

// ---------------------------------------------------------------- spin locks

fn efiSpinLock(*int w) unsafe {
    loop {
        if core.atomicCas(w, 0, 1) { return; }
        while core.atomicLoad(w) != 0 { efiPause(); }
    }
}

fn efiSpinUnlock(*int w) unsafe { core.atomicStore(w, 0); }

@cname("__bi_cpu_pause") extern c fn efiPause();
@cname("__bi_cpu_outb") extern c fn efiOutb(u16 port, u8 v);
@cname("__bi_cpu_inb") extern c fn efiInb(u16 port) : u8;
@cname("__bi_cpu_cli") extern c fn efiCli();
@cname("__bi_cpu_hlt") extern c fn efiHlt();
@cname("__bi_cpu_rdtsc") extern c fn efiRdtsc() : int;

// rawLock guards stdout.
fn rawLock(*u8 m) unsafe { efiSpinLock(mem.cast<int>(m)); }
fn rawUnlock(*u8 m) unsafe { efiSpinUnlock(mem.cast<int>(m)); }

// ---------------------------------------------------------------- output

const COM1 = 1016;

// serialInit sets COM1 up once; c[10] is 1 when it is there and 2 when
// it isn't (its scratch register doesn't keep a value: a PC without a
// legacy UART, or AArch64, where there are no ports), and output is
// dropped then.
fn serialInit() unsafe {
    let c = efiCells();
    if c[10] != 0 { return; }
    efiOutb(u16(COM1 + 7), u8(90));
    if efiInb(u16(COM1 + 7)) != u8(90) {
        c[10] = 2;
        return;
    }
    c[10] = 1;
    efiOutb(u16(COM1 + 1), u8(0));      // no interrupts
    efiOutb(u16(COM1 + 3), u8(128));    // DLAB
    efiOutb(u16(COM1), u8(1));          // 115200 baud
    efiOutb(u16(COM1 + 1), u8(0));
    efiOutb(u16(COM1 + 3), u8(3));      // 8N1
    efiOutb(u16(COM1 + 2), u8(199));    // FIFO on, cleared
    efiOutb(u16(COM1 + 4), u8(3));      // DTR, RTS
}

fn serialPut(int b) unsafe {
    var spins = 0;
    while (int(efiInb(u16(COM1 + 5))) & 32) == 0 && spins < 100000 { spins += 1; }
    efiOutb(u16(COM1), u8.wrap(b));
}

// conOutWrite writes UTF-8 bytes to the firmware console: as UCS-2 (code
// points past U+FFFF as U+FFFD), \n as \r\n, a chunk at a time.
fn conOutWrite(*u8 buf, int n) unsafe {
    let out = efiField(core.bitcast<*u8>(efiCells()[1]), 64);
    if mem.isNull(out) { return; }
    let f = core.bitcast<EfiOutputString>(efiField(out, 8));
    var [130]u16 chunk;
    var k = 0;
    var i = 0;
    while i < n {
        var cp = int(buf[i]);
        var len = 1;
        if cp >= 240 { cp = cp & 7; len = 4; } else if cp >= 224 { cp = cp & 15; len = 3; } else if cp >= 192 { cp = cp & 31; len = 2; }
        var j = 1;
        while j < len && i + j < n {
            cp = (cp << 6) | (int(buf[i + j]) & 63);
            j += 1;
        }
        i += len;
        if cp > 65535 || (cp >= 128 && cp < 192 && len == 1) { cp = 65533; }
        if cp == 10 {
            chunk[k] = u16(13);
            k += 1;
        }
        chunk[k] = u16.wrap(cp);
        k += 1;
        if k >= 126 || i >= n {
            chunk[k] = u16(0);
            f(out, mem.addr(chunk[0]));
            k = 0;
        }
    }
}

fn write(i32 fd, *u8 buf, int n) : int unsafe {
    let c = efiCells();
    if c[3] != 0 {
        let r = core.bitcast<EfiWriteHook>(core.bitcast<*u8>(c[3]))(fd, buf, n);
        if r < 0 {
            // errno is per thread (errnoPtr): a task on a worker reads its own
            c[11] = -r;
            errnoPtr()[0] = i32.wrap(-r);
            return -1;
        }
        return r;
    }
    if efiBoot() {
        conOutWrite(buf, n);
        return n;
    }
    // a hosted program has no ports of its own: until it sets a write
    // hook, its output goes nowhere
    if c[13] != 0 { return n; }
    serialInit();
    if c[10] == 2 { return n; }
    var i = 0;
    while i < n {
        if buf[i] == u8(10) { serialPut(13); }
        serialPut(int(buf[i]));
        i += 1;
    }
    n
}

// read has input only through a read hook (std.uefi.setReadHook); without
// one, every read is at the end.
fn read(i32 fd, *u8 buf, int n) : int unsafe {
    let c = efiCells();
    if c[4] != 0 {
        let r = core.bitcast<EfiReadHook>(core.bitcast<*u8>(c[4]))(fd, buf, n);
        if r < 0 {
            // errno is per thread (errnoPtr): a task on a worker reads its own
            c[11] = -r;
            errnoPtr()[0] = i32.wrap(-r);
            return -1;
        }
        return r;
    }
    0
}

// isatty asks init (VFS_IOCTL, TIOC_GET_SIZE): only a terminal, the
// console or a pty, answers with its size; anything else is E_NOTTY
fn isatty(i32 fd) : i32 unsafe {
    var [4]int mr = [0; 4];
    osmSlotCall(OSM_SLOT_VFS, OSM_VFS_IOCTL, int(fd), OSM_TIOC_GET_SIZE, 0, 0, 3, ref mr) >= 0 ? i32(1) : i32(0)
}

fn errnoPtr() : *i32 unsafe { mem.cast<i32>(mem.addr(osmTlsBlock()[66])) }

// getenv looks name up in the environment a hosted loader passed
// ("NAME=value" strings, a null after the last)
@cname("getenv") export c fn efiGetenv(*u8 name) : *u8 unsafe {
    let env = core.bitcast<*int>(efiCells()[14]);
    if mem.isNull(mem.cast<u8>(env)) { return mem.null<u8>(); }
    let n = efiStrlen(name);
    var i = 0;
    while env[i] != 0 {
        let e = core.bitcast<*u8>(env[i]);
        if efiMemcmp(e, name, n) == 0 && mem.offset(e, n)[0] == u8(61) { return mem.offset(e, n + 1); }
        i += 1;
    }
    mem.null<u8>()
}

// ---------------------------------------------------------------- ending

// exit ends the program: through the exit hook, or back to the firmware
// (Exit, with EFI_SUCCESS for 0 and EFI_ABORTED otherwise) while the boot
// services last, or else by stopping this processor.
@cname("exit") export c fn efiExit(i32 code) : never unsafe {
    let c = efiCells();
    if c[5] != 0 { core.bitcast<EfiExitHook>(core.bitcast<*u8>(c[5]))(code); }
    if efiBoot() {
        let status = code == i32(0) ? 0 : -9223372036854775787;
        core.bitcast<EfiExit>(efiField(efiBootServices(), 216))(core.bitcast<*u8>(c[0]), status, 0, mem.null<u8>());
    }
    // in user mode cli and hlt would fault: a hosted program spins
    if c[13] != 0 { loop { efiPause(); } }
    loop {
        efiCli();
        efiHlt();
    }
}

@cname("abort") export c fn efiAbort() : never unsafe { efiExit(i32(134)); }

// ---------------------------------------------------------------- memory functions

// the image's helpers (compiler/mpe/efi.bi, efi_arm64.bi): rep movsb and
// rep stosb on x86-64, ldp/stp loops on AArch64
@cname("__bi_mem_copy") unsafe extern c fn efiCopyBytes(*u8 dst, *u8 src, int n) : *u8;
@cname("__bi_mem_fill") unsafe extern c fn efiFillBytes(*u8 dst, i32 c, int n) : *u8;

@cname("memcpy") export c fn efiMemcpy(*u8 dst, *u8 src, int n) : *u8 unsafe {
    if n <= 0 { return dst; }
    efiCopyBytes(dst, src, n)
}

@cname("memmove") export c fn efiMemmove(*u8 dst, *u8 src, int n) : *u8 unsafe {
    let d = core.bitcast<int>(dst);
    let s = core.bitcast<int>(src);
    if d <= s || d >= s + n { return efiMemcpy(dst, src, n); }
    // overlapping with dst above src: back to front
    var i = n;
    while i >= 8 {
        i -= 8;
        let v = mem.cast<int>(mem.offset(src, i))[0];
        mem.cast<int>(mem.offset(dst, i))[0] = v;
    }
    while i > 0 {
        i -= 1;
        dst[i] = src[i];
    }
    dst
}

@cname("memset") export c fn efiMemset(*u8 dst, i32 c, int n) : *u8 unsafe {
    if n <= 0 { return dst; }
    efiFillBytes(dst, c, n)
}

@cname("memcmp") export c fn efiMemcmp(*u8 a, *u8 b, int n) : i32 unsafe {
    var i = 0;
    while i < n {
        let x = int(a[i]);
        let y = int(b[i]);
        if x != y { return x < y ? i32(-1) : i32(1); }
        i += 1;
    }
    i32(0)
}

@cname("strlen") export c fn efiStrlen(*u8 s) : int unsafe {
    var i = 0;
    while s[i] != u8(0) { i += 1; }
    i
}

@cname("memchr") export c fn efiMemchr(*u8 s, i32 c, int n) : *u8 unsafe {
    let b = u8.wrap(int(c) & 255);
    var i = 0;
    while i < n {
        if s[i] == b { return mem.offset(s, i); }
        i += 1;
    }
    mem.null<u8>()
}

@cname("strerror") export c fn efiStrerror(i32 e) : *u8 unsafe {
    match int(e) {
        0 => "success".cstr(),
        1 => "operation not permitted".cstr(),
        2 => "no such file or directory".cstr(),
        3 => "no such process".cstr(),
        4 => "interrupted".cstr(),
        5 => "input/output error".cstr(),
        8 => "exec format error".cstr(),
        9 => "bad file descriptor".cstr(),
        10 => "no child processes".cstr(),
        11 => "resource temporarily unavailable".cstr(),
        12 => "cannot allocate memory".cstr(),
        13 => "permission denied".cstr(),
        16 => "device or resource busy".cstr(),
        17 => "file exists".cstr(),
        19 => "no such device".cstr(),
        20 => "not a directory".cstr(),
        21 => "is a directory".cstr(),
        22 => "invalid argument".cstr(),
        24 => "too many open files".cstr(),
        25 => "not a typewriter".cstr(),
        27 => "file too large".cstr(),
        28 => "no space left on device".cstr(),
        29 => "illegal seek".cstr(),
        32 => "broken pipe".cstr(),
        36 => "file name too long".cstr(),
        38 => "function not implemented".cstr(),
        39 => "directory not empty".cstr(),
        _ => "I/O error".cstr(),
    }
}

// ---------------------------------------------------------------- heap

// The heap: blocks with a 16-byte header, kept on one free list per size
// once freed. A block of size class k (k from 5) is 2^k bytes, its header
// included; one of class k + EFI_FULL has room for 2^k bytes beside its
// header, so that a page buffer or a list of 2^k bytes takes 2^k + 16 and
// not 2^(k+1). The header holds the class; blocks over EFI_BIG
// bytes are whole runs of pages, kept on a best-fit list, and those of
// 2 MiB and more are spans (efiSpans). New blocks come
// from the current region, a bump allocation; a region runs out and the
// next one comes from the grow hook, or the boot services' pages, or
// std.uefi.heapAdd.
//
// heap cells (rt.efiheap): [0] region next, [1] region end,
// [2 + c] free list of size class c (c < 40), [42] big free list
fn efiHeap() : *int unsafe { mem.cast<int>(core.static<[48]int>("rt.efiheap")) }

// Blocks of 2 MiB and more are spans: 2 MiB-aligned runs of whole 2 MiB
// pages. Free spans are kept in a table beside the heap, not in the
// spans themselves, so a free span touches none of its pages: one given
// back to the loader (efiRelease) keeps none of them, and neighbours
// merge. rt.efispans: [0] how many, then (address, size) pairs.
const EFI_SPANS = 512;
fn efiSpans() : *int unsafe { mem.cast<int>(core.static<[1025]int>("rt.efispans")) }

const EFI_HDR = 16;
const EFI_MINK = 5;
const EFI_BIGK = 20;            // classes up to 1 MiB; bigger blocks are runs of pages
const EFI_FULL = 16;            // class k + EFI_FULL holds 2^k bytes (5 + 16 to 20 + 16)
const EFI_GROW = 8388608;       // the heap grows by at least 8 MiB
const EFI_BIGLIST = 42;
// a freed span this big gives its pages back to the loader, when its grow
// hook takes pages back (efiCells [15]): the hook is called with
// -(address | count), the address of the first page and how many there
// are, and pages them in again, zeroed, when they are touched. A server
// that once held a large download doesn't keep its peak heap for good.
// A 2 MiB span stays, for the next one.
const EFI_RELEASE_MIN = 4194304;
const EFI_PAGE2M = 2097152;

// efiRelease gives back the pages of the span at p (size bytes), before
// it goes in the table, while no other thread can have it.
fn efiRelease(*u8 p, int size) unsafe {
    let c = efiCells();
    if size < EFI_RELEASE_MIN || c[15] != 1 || c[7] == 0 { return; }
    let _ = core.bitcast<EfiGrowHook>(core.bitcast<*u8>(c[7]))(0 - (core.bitcast<int>(p) | (size / EFI_PAGE2M)));
}

// efiSpanTake: the best-fitting free span for size bytes, cut to size
// (the rest stays free); 0 when none fits. Under the heap's lock.
fn efiSpanTake(int size) : int unsafe {
    let t = efiSpans();
    var best = -1;
    var i = 0;
    while i < t[0] {
        let s = t[2 + 2 * i];
        if s >= size && (best < 0 || s < t[2 + 2 * best]) {
            best = i;
            if s == size { break; }
        }
        i += 1;
    }
    if best < 0 { return 0; }
    let a = t[1 + 2 * best];
    let s = t[2 + 2 * best];
    if s > size {
        t[1 + 2 * best] = a + size;
        t[2 + 2 * best] = s - size;
    } else {
        t[0] -= 1;
        t[1 + 2 * best] = t[1 + 2 * t[0]];
        t[2 + 2 * best] = t[2 + 2 * t[0]];
    }
    a
}

// efiSpanPut makes the span at a free, merged with free neighbours; a
// span the full table can't hold is dropped (its pages given back, when
// the loader takes them). Under the heap's lock.
fn efiSpanPut(int a0, int s0) unsafe {
    let t = efiSpans();
    var a = a0;
    var size = s0;
    var i = 0;
    while i < t[0] {
        let ea = t[1 + 2 * i];
        let es = t[2 + 2 * i];
        if ea + es == a || a + size == ea {
            if ea < a { a = ea; }
            size += es;
            t[0] -= 1;
            t[1 + 2 * i] = t[1 + 2 * t[0]];
            t[2 + 2 * i] = t[2 + 2 * t[0]];
            i = 0;
            continue;
        }
        i += 1;
    }
    if t[0] >= EFI_SPANS { return; }
    t[1 + 2 * t[0]] = a;
    t[2 + 2 * t[0]] = size;
    t[0] += 1;
}

// efiAddRegion makes [p, p + n) the heap's current region. One that starts
// where the current one ends makes that longer; else what is left of the
// old one is freed for later requests.
fn efiAddRegion(*u8 p, int n) unsafe {
    let h = efiHeap();
    if h[1] != 0 && core.bitcast<int>(p) == h[1] {
        h[1] += n;
        return;
    }
    efiSpare(h[0], h[1]);
    var a = (core.bitcast<int>(p) + 15) & -16;
    h[0] = a;
    h[1] = core.bitcast<int>(p) + n;
}

// efiSpare puts the memory from a (16-byte aligned) to end, which no block
// had yet, on the free lists: as big blocks, short of a span's size, and
// what is left as the largest class that fits, and so on.
fn efiSpare(int a, int end) unsafe {
    let h = efiHeap();
    var at = a;
    while end - at > (1 << EFI_BIGK) {
        var size = (end - at) & -16;
        if size > EFI_PAGE2M - 4096 { size = EFI_PAGE2M - 4096; }
        let b = core.bitcast<*int>(at);
        b[0] = size;
        b[2] = h[EFI_BIGLIST];
        h[EFI_BIGLIST] = at;
        at += size;
    }
    var k = EFI_BIGK;
    while k >= EFI_MINK {
        if end - at >= 1 << k {
            let b = core.bitcast<*int>(at);
            b[0] = k;
            b[2] = h[2 + k];
            h[2 + k] = at;
            at += 1 << k;
        }
        k -= 1;
    }
}

// efiGrow gets a region of at least n bytes; false when there is none.
fn efiGrow(int n) : bool unsafe {
    let c = efiCells();
    var size = n + 4096;
    if size < EFI_GROW { size = EFI_GROW; }
    size = (size + 4095) & -4096;
    if c[7] != 0 {
        let p = core.bitcast<EfiGrowHook>(core.bitcast<*u8>(c[7]))(size);
        if mem.isNull(p) { return false; }
        efiAddRegion(p, size);
        return true;
    }
    if !efiBoot() { return false; }
    var int addr = 0;
    // AllocateAnyPages, EfiLoaderData
    let st = core.bitcast<EfiAllocatePages>(efiField(efiBootServices(), 40))(0, 2, size / 4096, mem.addr(addr));
    if st != 0 { return false; }
    efiAddRegion(core.bitcast<*u8>(addr), size);
    true
}

fn efiBump(int n) : *u8 unsafe {
    let h = efiHeap();
    if h[1] - h[0] < n {
        if !efiGrow(n) { return mem.null<u8>(); }
    }
    let p = core.bitcast<*u8>(h[0]);
    h[0] += n;
    p
}

// efiBumpSpan: a new 2 MiB-aligned span of size bytes from the region
fn efiBumpSpan(int size) : *u8 unsafe {
    let h = efiHeap();
    var a = (h[0] + EFI_PAGE2M - 1) & -EFI_PAGE2M;
    if h[1] - a < size {
        if !efiGrow(size + EFI_PAGE2M) { return mem.null<u8>(); }
        a = (h[0] + EFI_PAGE2M - 1) & -EFI_PAGE2M;
    }
    // the way to the next 2 MiB boundary is memory too
    efiSpare(h[0], a);
    h[0] = a + size;
    core.bitcast<*u8>(a)
}

// efiClassOf: the size class of a request for n bytes, 2^EFI_BIGK at most
fn efiClassOf(int n) : int {
    var k = EFI_MINK;
    while (1 << k) < n { k += 1; }
    n <= (1 << k) - EFI_HDR ? k : k + EFI_FULL
}

// efiClassSize: the bytes a block of class c takes, its header included
fn efiClassSize(int c) : int { c <= EFI_BIGK ? 1 << c : (1 << (c - EFI_FULL)) + EFI_HDR }

fn efiAlloc(int n) : *u8 unsafe {
    if n < 0 { return mem.null<u8>(); }
    let h = efiHeap();
    let lock = mem.addr(efiCells()[8]);
    efiSpinLock(lock);
    var p = mem.null<u8>();
    if n <= (1 << EFI_BIGK) {
        let k = efiClassOf(n);
        let head = h[2 + k];
        if head != 0 {
            p = core.bitcast<*u8>(head);
            h[2 + k] = mem.cast<int>(mem.offset(p, EFI_HDR))[0];
        } else {
            p = efiBump(efiClassSize(k));
            if !mem.isNull(p) { mem.cast<int>(p)[0] = k; }
        }
    } else if n + EFI_HDR >= EFI_PAGE2M {
        let size = (n + EFI_HDR + EFI_PAGE2M - 1) & -EFI_PAGE2M;
        let a = efiSpanTake(size);
        p = a != 0 ? core.bitcast<*u8>(a) : efiBumpSpan(size);
        if !mem.isNull(p) { mem.cast<int>(p)[0] = size; }
    } else {
        let size = (n + EFI_HDR + 4095) & -4096;
        // the best fit among the freed big blocks ([0] size, [2] next), not
        // the first: a big free block isn't spent on a small request
        var prev = 0;
        var cur = h[EFI_BIGLIST];
        var best = 0;
        var bestPrev = 0;
        while cur != 0 {
            let b = core.bitcast<*int>(cur);
            if b[0] >= size && (best == 0 || b[0] < core.bitcast<*int>(best)[0]) {
                best = cur;
                bestPrev = prev;
                if b[0] == size { break; }
            }
            prev = cur;
            cur = b[2];
        }
        if best != 0 {
            let b = core.bitcast<*int>(best);
            if bestPrev == 0 { h[EFI_BIGLIST] = b[2]; } else { core.bitcast<*int>(bestPrev)[2] = b[2]; }
            // what it has over goes back on the list, when that is still
            // a big block: a freed 60 MiB block serves a 2 MiB request and
            // keeps 58 MiB for the next, instead of going whole
            let rest = b[0] - size;
            if rest > (1 << EFI_BIGK) {
                b[0] = size;
                let r = core.bitcast<*int>(best + size);
                r[0] = rest;
                r[2] = h[EFI_BIGLIST];
                h[EFI_BIGLIST] = best + size;
            }
            p = core.bitcast<*u8>(best);
        }
        if mem.isNull(p) {
            p = efiBump(size);
            if !mem.isNull(p) { mem.cast<int>(p)[0] = size; }
        }
    }
    efiSpinUnlock(lock);
    if mem.isNull(p) { return p; }
    mem.offset(p, EFI_HDR)
}

// a block's header: [0] its class (under 64) or its size in bytes
fn efiBlockSize(*u8 q) : int unsafe {
    let v = mem.cast<int>(mem.offset(q, -EFI_HDR))[0];
    if v < 64 { return efiClassSize(v) - EFI_HDR; }
    v - EFI_HDR
}

@cname("malloc") export c fn efiMalloc(int n) : *u8 unsafe { efiAlloc(n) }

@cname("calloc") export c fn efiCalloc(int n, int size) : *u8 unsafe {
    let total = n * size;
    let p = efiAlloc(total);
    if !mem.isNull(p) { efiMemset(p, i32(0), total); }
    p
}

@cname("free") export c fn efiFree(*u8 q) unsafe {
    if mem.isNull(q) { return; }
    let p = mem.offset(q, -EFI_HDR);
    let v = mem.cast<int>(p)[0];
    let h = efiHeap();
    let lock = mem.addr(efiCells()[8]);
    if v >= EFI_PAGE2M {
        efiRelease(p, v);
        efiSpinLock(lock);
        efiSpanPut(core.bitcast<int>(p), v);
        efiSpinUnlock(lock);
        return;
    }
    efiSpinLock(lock);
    if v < 64 {
        mem.cast<int>(q)[0] = h[2 + v];
        h[2 + v] = core.bitcast<int>(p);
    } else {
        mem.cast<int>(p)[2] = h[EFI_BIGLIST];
        h[EFI_BIGLIST] = core.bitcast<int>(p);
    }
    efiSpinUnlock(lock);
}

@cname("realloc") export c fn efiRealloc(*u8 q, int n) : *u8 unsafe {
    if mem.isNull(q) { return efiAlloc(n); }
    let have = efiBlockSize(q);
    if n <= have { return q; }
    let r = efiAlloc(n);
    if mem.isNull(r) { return r; }
    efiMemcpy(r, q, have);
    efiFree(q);
    r
}

// ---------------------------------------------------------------- numbers

@cname("strtoll") export c fn efiStrtoll(*u8 s, *u8 end, i32 base) : i64 unsafe {
    var i = 0;
    while s[i] == u8(32) || (s[i] >= u8(9) && s[i] <= u8(13)) { i += 1; }
    var neg = false;
    if s[i] == u8(45) || s[i] == u8(43) {
        neg = s[i] == u8(45);
        i += 1;
    }
    var b = int(base);
    if (b == 0 || b == 16) && s[i] == u8(48) && (s[i + 1] == u8(120) || s[i + 1] == u8(88)) {
        b = 16;
        i += 2;
    }
    if b == 0 { b = s[i] == u8(48) ? 8 : 10; }
    var v = 0;
    loop {
        let ch = int(s[i]);
        var d = 99;
        if ch >= 48 && ch <= 57 { d = ch - 48; } else if ch >= 97 && ch <= 122 { d = ch - 87; } else if ch >= 65 && ch <= 90 { d = ch - 55; }
        if d >= b { break; }
        v = v * b + d;
        i += 1;
    }
    if !mem.isNull(end) { mem.cast<int>(end)[0] = core.bitcast<int>(mem.offset(s, i)); }
    i64(neg ? -v : v)
}

@cname("strtod") export c fn efiStrtod(*u8 s, *u8 end) : f64 unsafe {
    var used = 0;
    let v = efiParseFloat(s, ref used);
    if !mem.isNull(end) { mem.cast<int>(end)[0] = core.bitcast<int>(mem.offset(s, used)); }
    v
}

// fmtFloatC formats val as printf's %.*f, %.*e or %.*g with precision
// prec (the conversion is fmt's last byte before the NUL), exactly, into
// buf (n bytes with the NUL), and returns the length it needs.
fn fmtFloatC(*u8 buf, int n, *u8 fmt, i32 prec, f64 val) : i32 unsafe {
    let conv = int(fmt[efiStrlen(fmt) - 1]);
    let s = efiFormatFloat(val, int(prec), conv);
    var i = 0;
    while i < s.len() && i < n - 1 {
        buf[i] = s.byteAt(i);
        i += 1;
    }
    if n > 0 { buf[i] = u8(0); }
    i32(s.len())
}

// ---------------------------------------------------------------- OSMX syscalls

@cname("__bi_cpu_syscall") unsafe extern c fn osmRtSyscall(*u64 regs);

const OSM_SYS_CALL = 2;
const OSM_SYS_YIELD = 7;
const OSM_SYS_CLOCK = 9;
const OSM_SYS_TLS = 13;
const OSM_SYS_FUTEX = 14;
const OSM_FUTEX_WAIT = 0;
const OSM_FUTEX_WAKE = 1;
const OSM_SLOT_PROC = 2;
const OSM_PROC_SLEEP = 16;
const OSM_PROC_UPTIME = 17;
const OSM_PROC_THREAD = 23;
const OSM_PROC_THREAD_EXIT = 24;
const OSM_PROC_MMAP = 33;
const OSM_PROC_MUNMAP = 34;
const OSM_PROC_MPROTECT = 35;
const OSM_TIOC_GET_SIZE = 1;

fn osmRawSys(int n, int cptr, int info, int w0, int w1, int w2, int w3) : int unsafe {
    var [11]u64 r = [u64(0); 11];
    r[0] = u64.wrap(n);
    r[1] = u64.wrap(cptr);
    r[2] = u64.wrap(info);
    r[3] = u64.wrap(w0);
    r[4] = u64.wrap(w1);
    r[5] = u64.wrap(w2);
    r[6] = u64.wrap(w3);
    osmRtSyscall(mem.addr(r[0]));
    core.bitcast<int>(r[0])
}

fn osmProcCall4(int label, int w0, int w1, int w2, int w3, int nWords, ref [4]int outMr) : int unsafe {
    var [11]u64 r = [u64(0); 11];
    r[0] = u64.wrap(OSM_SYS_CALL);
    r[1] = u64.wrap(OSM_SLOT_PROC);
    r[2] = u64.wrap((label << 16) | (nWords & 4095));
    r[3] = u64.wrap(w0);
    r[4] = u64.wrap(w1);
    r[5] = u64.wrap(w2);
    r[6] = u64.wrap(w3);
    osmRtSyscall(mem.addr(r[0]));
    for i in 0..4 { outMr[i] = core.bitcast<int>(r[3 + i]); }
    let st = core.bitcast<int>(r[0]);
    if st != 0 { return -38; }
    outMr[0]
}

// Descriptor numbers change hands (closed, given out again) under caches
// kept by number (std.net's ring mappings). Each of std's paths that
// closes a descriptor counts a turn of its number, as do std.net's new
// sockets and std.os.osmx's forgetFd (for a close or dup2 made outside
// std); an entry of such a cache holds while the count it was made at does
struct OsmFdTurns {
    [256]int n;
}

fn osmFdTurnsSt() : *OsmFdTurns unsafe { core.static<OsmFdTurns>("rt.osmfdturns") }

// osmFdTurned: fd was closed, or is another descriptor now
fn osmFdTurned(int fd) unsafe {
    if fd >= 0 && fd < 256 { core.atomicAdd(mem.addr(osmFdTurnsSt()[0].n[fd]), 1); }
}

// osmFdTurns: how many times fd has turned
fn osmFdTurns(int fd) : int unsafe {
    if fd < 0 || fd >= 256 { return 0; }
    core.atomicLoad(mem.addr(osmFdTurnsSt()[0].n[fd]))
}

// osmIpcBufAddr: this thread's IPC buffer, asked of the kernel once and
// kept in its thread block
fn osmIpcBufAddr() : int unsafe {
    let b = osmTlsBlock();
    if b[OSM_TLS_IPCBUF] != 0 { return b[OSM_TLS_IPCBUF]; }
    var va = osmRawSys(OSM_SYS_TLS, 2, 0, 0, 0, 0, 0);
    if va == 0 { va = 549756862464; }
    b[OSM_TLS_IPCBUF] = va;
    va
}

fn osmFutexWait(*int uaddr, int val, int timeoutNs) : int unsafe {
    osmRawSys(OSM_SYS_FUTEX, OSM_FUTEX_WAIT, core.bitcast<int>(uaddr), val, timeoutNs, 0, 0)
}

fn osmFutexWake(*int uaddr, int count) : int unsafe {
    osmRawSys(OSM_SYS_FUTEX, OSM_FUTEX_WAKE, core.bitcast<int>(uaddr), count, 0, 0, 0)
}

fn osmMmap(int bytes, int prot, int flags, int hint) : *u8 unsafe {
    var [4]int mr = [0; 4];
    let rc = osmProcCall4(OSM_PROC_MMAP, hint, bytes, prot, flags, 4, ref mr);
    if rc < 0 { return mem.null<u8>(); }
    core.bitcast<*u8>(mr[1])
}

fn osmMunmap(*u8 p, int bytes) unsafe {
    var [4]int mr = [0; 4];
    let _ = osmProcCall4(OSM_PROC_MUNMAP, core.bitcast<int>(p), bytes, 0, 0, 2, ref mr);
}

fn osmMprotect(*u8 p, int bytes, int prot) : int unsafe {
    var [4]int mr = [0; 4];
    osmProcCall4(OSM_PROC_MPROTECT, core.bitcast<int>(p), bytes, prot, 0, 3, ref mr)
}

// ---------------------------------------------------------------- per-thread TLS

// Per-thread block of OSM_TLS_WORDS ints, its address the thread's
// Tcb.fsBase (SYS_TLS 1), which the kernel keeps in the thread pointer
// (FS's base on x86-64, TPIDR_EL0 on AArch64):
//   [0] task/worker slot   [1] tlsInit flag   [2..65] 64 TLS keys
//   [66] errno             [67] the block's own address
//   [68] the thread's IPC buffer (0: not asked yet)
// Once sysInit has given the main thread its block (rt.osmtlsfast), every
// thread has one before it runs any std code (osmRtThreadEntry), so the
// block is read from the thread pointer with no system call: the
// scheduler and the heap look it up many times a wake, and SYS_TLS 0 each
// time cost an idle program tens of thousands of calls a second.
const EFI_KEYS = 64;
const OSM_TLS_WORDS = 72;
const OSM_TLS_SELF = 67;
const OSM_TLS_IPCBUF = 68;

@cname("__bi_cpu_tp_load") unsafe extern c fn osmTpLoad(int off) : int;

fn osmMainTls() : *int unsafe { mem.cast<int>(core.static<[72]int>("rt.osmtls0")) }

fn osmTlsFast() : bool unsafe { core.atomicLoad(core.static<int>("rt.osmtlsfast")) != 0 }

// osmTlsNew: a thread block, for the thread that SYS_TLS 1 then gives it
fn osmTlsNew() : *int unsafe {
    let tls = mem.cast<int>(efiCalloc(OSM_TLS_WORDS, 8));
    tls[1] = 1;
    tls[OSM_TLS_SELF] = core.bitcast<int>(tls);
    tls
}

fn osmTlsBlock() : *int unsafe {
    if osmTlsFast() { return core.bitcast<*int>(osmTpLoad(OSM_TLS_SELF * 8)); }
    let p = osmRawSys(OSM_SYS_TLS, 0, 0, 0, 0, 0, 0);
    if p != 0 { return core.bitcast<*int>(p); }
    let m = osmMainTls();
    m[OSM_TLS_SELF] = core.bitcast<int>(m);
    let _ = osmRawSys(OSM_SYS_TLS, 1, core.bitcast<int>(m), 0, 0, 0, 0);
    m
}

// osmTlsStart gives the main thread its block, as the program starts: from
// then on the block is read from the thread pointer. Not when the kernel
// refuses it (no thread pointer to read).
fn osmTlsStart() unsafe {
    let m = osmMainTls();
    m[OSM_TLS_SELF] = core.bitcast<int>(m);
    let p = osmRawSys(OSM_SYS_TLS, 0, 0, 0, 0, 0, 0);
    if p != 0 && p != core.bitcast<int>(m) { return; }
    if osmRawSys(OSM_SYS_TLS, 1, core.bitcast<int>(m), 0, 0, 0, 0) != 0 { return; }
    if osmTpLoad(OSM_TLS_SELF * 8) != core.bitcast<int>(m) { return; }
    core.atomicStore(core.static<int>("rt.osmtlsfast"), 1);
}

fn tlsInit() unsafe { osmTlsBlock()[1] = 1; }
fn tlsReady() : bool unsafe { osmTlsBlock()[1] != 0 }
fn tlsGet() : *u8 unsafe { bitsPtr(osmTlsBlock()[0]) }
fn tlsSet(*u8 v) unsafe { osmTlsBlock()[0] = ptrBits(v); }

fn efiKeyNew() : int unsafe {
    let k = core.atomicAdd(core.static<int>("rt.efikeys"), 1) + 1;
    if k >= EFI_KEYS { efiFatal("too many thread-local keys"); }
    k
}

fn trapKeyNew() : int unsafe { efiKeyNew() }
fn trapKeyGet(int key) : *u8 unsafe { bitsPtr(osmTlsBlock()[1 + key]) }
fn trapKeySet(int key, *u8 v) unsafe { osmTlsBlock()[1 + key] = ptrBits(v); }

// ---------------------------------------------------------------- sync (futex)

fn syncNew() : Sync unsafe { Sync { mu: efiCalloc(1, 8), cv: efiCalloc(1, 8) } }
fn syncLock(view Sync s) unsafe {
    let w = mem.cast<int>(s.mu);
    var spins = 0;
    loop {
        if core.atomicCas(w, 0, 1) { return; }
        if spins < 32 {
            efiPause();
            spins += 1;
        } else {
            let _ = osmFutexWait(w, 1, 5000000);
        }
    }
}

fn syncUnlock(view Sync s) unsafe {
    let w = mem.cast<int>(s.mu);
    core.atomicStore(w, 0);
    let _ = osmFutexWake(w, 1);
}

fn syncWait(view Sync s) unsafe {
    let cv = mem.cast<int>(s.cv);
    let seq = core.atomicLoad(cv);
    syncUnlock(s);
    let _ = osmFutexWait(cv, seq, 0);
    syncLock(s);
}

fn syncWaitFor(view Sync s, int ns) unsafe {
    let cv = mem.cast<int>(s.cv);
    let seq = core.atomicLoad(cv);
    syncUnlock(s);
    if ns > 0 {
        let _ = osmFutexWait(cv, seq, ns);
    } else {
        sysYield();
    }
    syncLock(s);
}

fn syncNotify(view Sync s) unsafe {
    let cv = mem.cast<int>(s.cv);
    core.atomicAdd(cv, 1);
    let _ = osmFutexWake(cv, 1000000);
}

fn syncNotifyOne(view Sync s) unsafe {
    let cv = mem.cast<int>(s.cv);
    core.atomicAdd(cv, 1);
    let _ = osmFutexWake(cv, 1);
}

fn syncFree(view Sync s) unsafe {
    efiFree(s.mu);
    efiFree(s.cv);
}

// ---------------------------------------------------------------- time

fn nowNanos() : int unsafe {
    let c = efiCells();
    if c[6] != 0 { return core.bitcast<EfiClockHook>(core.bitcast<*u8>(c[6]))(); }
    osmRawSys(OSM_SYS_CLOCK, 0, 0, 0, 0, 0, 0)
}

fn unixNanos() : int unsafe {
    let w = osmRawSys(OSM_SYS_CLOCK, 2, 0, 0, 0, 0, 0);
    w > 0 ? w : nowNanos()
}

// sleepRaw: a timed wait on a word nobody wakes, which the kernel ends at
// its deadline (futex.bi's one-shot timer), in this thread with no call to
// init (lib/os.bi's sleep does the same). A short sleep used to spin on
// SYS_YIELD until the clock passed (hundreds of system calls a sleep, and
// the scheduler's monitor sleeps 100 us at a time while it watches for
// tasks no worker polls for), and a longer one was a PROC_SLEEP call that
// woke init's timer as well as this thread.
fn sleepRaw(int ns) unsafe {
    if ns <= 0 { return; }
    let end = nowNanos() + ns;
    var [1]int word = [0];
    loop {
        let left = end - nowNanos();
        if left <= 0 { return; }
        let r = osmFutexWait(mem.addr(word[0]), 0, left);
        // a kernel without timed waits refuses them (lib/os.bi's test):
        // init's timer, or the old spin for a short sleep
        if r != 0 && r != -110 && r != -11 {
            if left >= 500000 {
                var [4]int mr = [0; 4];
                let _ = osmProcCall4(OSM_PROC_SLEEP, left, 0, 0, 0, 1, ref mr);
                return;
            }
            sysYield();
        }
    }
}

fn cpuCount() : int unsafe {
    let cell = core.static<int>("rt.osmcpus");
    if cell[0] > 0 { return cell[0]; }
    var [4]int mr = [0; 4];
    let rc = osmProcCall4(OSM_PROC_UPTIME, 0, 0, 0, 0, 0, ref mr);
    let n = (rc == 0 && mr[2] > 0) ? mr[2] : 1;
    // Cap worker count cleanly to 4 on OSMX to keep init thread slots plentiful
    let capped = n > 4 ? 4 : n;
    cell[0] = capped;
    capped
}

fn sysYield() unsafe {
    let _ = osmRawSys(OSM_SYS_YIELD, 0, 0, 0, 0, 0, 0);
}

// ---------------------------------------------------------------- threads

const THREAD_STACK_DEFAULT = 0;

fn efiFatal(str msg) unsafe {
    let line = "fatal: {msg}\n";
    write(i32(2), line.cstr(), line.len());
    efiAbort();
}

export c fn osmRtThreadEntry(int blockAddr, int tid) {
    unsafe {
        // the thread block first, before anything reads it: its starter
        // made it (threadStartStack)
        let blk = core.bitcast<*int>(blockAddr);
        let tls = core.bitcast<*int>(blk[2]);
        let _ = osmRawSys(OSM_SYS_TLS, 1, core.bitcast<int>(tls), 0, 0, 0, 0);
        let which = blk[0];
        let arg = core.bitcast<*u8>(blk[1]);
        efiFree(core.bitcast<*u8>(blk));
        if which == 2 { let _ = workerMain(arg); }
        else if which == 3 { let _ = monitorMain(arg); }
        else if which == 4 { let _ = threadFnMain(arg); }
        else { let _ = poolWorker(arg); }
        // its last steps on the main thread's block, as with none
        // (osmTlsBlock): the heap frees this one meanwhile
        let _ = osmRawSys(OSM_SYS_TLS, 1, core.bitcast<int>(osmMainTls()), 0, 0, 0, 0);
        efiFree(core.bitcast<*u8>(tls));
        var [4]int mr = [0; 4];
        let _ = osmProcCall4(OSM_PROC_THREAD_EXIT, tid, 0, 0, 0, 1, ref mr);
        loop { sysYield(); }
    }
}

fn threadStart(int which, *u8 arg) unsafe { threadStartStack(which, arg, 0); }

fn threadSpawnFn(*u8 arg, int stack) unsafe { threadStartStack(4, arg, stack); }

fn threadStartStack(int which, *u8 arg, int stack) unsafe {
    markThreaded();
    let blk = mem.cast<int>(efiCalloc(3, 8));
    blk[0] = which;
    blk[1] = core.bitcast<int>(arg);
    blk[2] = core.bitcast<int>(osmTlsNew());
    let entry = core.bitcast<int>(core.fnAddr(osmRtThreadEntry));
    var [4]int mr = [0; 4];
    let tid = osmProcCall4(OSM_PROC_THREAD, entry, core.bitcast<int>(blk), 0, 0, 2, ref mr);
    if tid < 0 {
        efiFree(core.bitcast<*u8>(core.bitcast<*int>(blk[2])));
        efiFree(core.bitcast<*u8>(blk));
        efiFatal("threadStart: PROC_THREAD failed ({tid})");
    }
}

// ---------------------------------------------------------------- BismuthAllocator

// heapOsMap maps n bytes of zeroed memory aligned to align (a power of
// two), and gives back what it mapped past them to align them: heapOsUnmap
// frees only the n bytes.
fn heapOsMap(int n, int align) : *u8 unsafe {
    let extra = align > 4096 ? align : 0;
    let raw = osmMmap(n + extra, 3, 0x22, 0);
    if !mem.isNull(raw) {
        let r = core.bitcast<int>(raw);
        let a = (r + align - 1) & (0 - align);
        if a > r { osmMunmap(raw, a - r); }
        let tail = r + extra - a;
        if tail > 0 { osmMunmap(core.bitcast<*u8>(a + n), tail); }
        return core.bitcast<*u8>(a);
    }
    let fb = efiAlloc(n + align);
    if mem.isNull(fb) { return fb; }
    let a = (core.bitcast<int>(fb) + align - 1) & (0 - align);
    let p = core.bitcast<*u8>(a);
    efiMemset(p, i32(0), n);
    p
}

fn heapOsUnmap(*u8 p, int n) unsafe { osmMunmap(p, n); }
fn heapOsNoHuge(*u8 p, int n) {}
fn heapOsDiscard(*u8 p, int n) {}
fn heapOsDecommit(*u8 p, int n) {}
fn heapOsCommit(*u8 p, int n) : bool { true }
fn heapOsPageSize() : int { 4096 }

fn heapTlsNew(*u8 dtor) : int unsafe { efiKeyNew() }
fn heapTlsGet(int key) : *u8 unsafe { bitsPtr(osmTlsBlock()[1 + key]) }
fn heapTlsSet(int key, *u8 v) unsafe { osmTlsBlock()[1 + key] = ptrBits(v); }

const CLOCK_REALTIME = 0;
const CLOCK_MONOTONIC = 1;
const SC_NPROCESSORS_ONLN = 84;
const SC_PAGESIZE = 30;
const MAP_PRIVATE_ANON = 34;
const MADV_NOHUGEPAGE = 0;
const MADV_GIVE_BACK = 4;
const MADV_TAKE_BACK = 0;

// how much print collects before it writes (a terminal's is written at
// each print), the most worker threads, and a worker's run queue in fibers
const OUT_CAP = 65536;
const RT_MAXW = 512;
const RT_RQ = 256;
// whether tables made at run time are too large for the memory there is
const RT_SMALL = false;
fn ryuFixed() : *u64 unsafe { mem.null<u64>() }

extern c fn strtod(*u8 s, *u8 end) : f64;
extern c fn strtoll(*u8 s, *u8 end, i32 base) : i64;
