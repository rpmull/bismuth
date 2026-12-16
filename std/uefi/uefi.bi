// UEFI programs (bic build --target uefi): the firmware's services while
// they last, and the runtime's hooks for a program that runs on after
// them, or that another loader started (an operating system's programs).
//
//     import std.uefi;
//
//     fn main() : void ! uefi.EfiError {
//         let fb = uefi.framebuffer()?;
//         print("{fb.width}x{fb.height}");
//         let map = uefi.exitBootServices()?;   // the firmware is gone now
//         ...
//     }
//
// The runtime's state is shared with std/core/sys_uefi.bi, cells of the
// named static rt.efi (efiCells there lists them).

fn cells() : *int unsafe { mem.cast<int>(core.static<[16]int>("rt.efi")) }

// EfiError is a failed service call: the EFI_STATUS it returned.
enum EfiError {
    Status(int code),
    // the program wasn't started by the firmware, or ExitBootServices ran
    NoBootServices,
    NotFound(str what),
}

// the low bits of an EFI_STATUS with the error bit set
const EFI_BUFFER_TOO_SMALL = 5;
const EFI_ERROR_BIT = -9223372036854775807 - 1;

fn field(*u8 base, int off) : *u8 unsafe { core.bitcast<*u8>(mem.cast<int>(mem.offset(base, off))[0]) }

// imageHandle is the EFI_HANDLE the firmware started the program with
// (the first value a loader passed).
fn imageHandle() : *u8 unsafe { core.bitcast<*u8>(cells()[0]) }

// systemTable is the EFI_SYSTEM_TABLE, or what another loader passed.
fn systemTable() : *u8 unsafe { core.bitcast<*u8>(cells()[1]) }

// hasBootServices reports whether the boot services can be called: the
// firmware started the program and exitBootServices hasn't run.
fn hasBootServices() : bool unsafe { cells()[2] != 0 }

fn bootServices() : *u8 unsafe { field(systemTable(), 96) }
fn runtimeServices() : *u8 unsafe { field(systemTable(), 88) }

fn needBoot() : void ! EfiError {
    if !hasBootServices() { return EfiError.NoBootServices; }
}

fn check(int status) : void ! EfiError {
    if status != 0 { return EfiError.Status(status); }
}

// ---------------------------------------------------------------- hooks

// setWriteHook sends the program's output (print, eprint) to f, an
// export c fn's address (core.fnAddr) taking (i32 fd, *u8 bytes, int n)
// and returning how many it wrote; null puts the default back.
fn setWriteHook(*u8 f) unsafe { cells()[3] = core.bitcast<int>(f); }

// setReadHook gives the program's input (std.io.stdin) from f, with
// write's shape; it returns 0 at the end.
fn setReadHook(*u8 f) unsafe { cells()[4] = core.bitcast<int>(f); }

// setExitHook makes f (taking i32 code) end the program: os.exit, a panic
// and main's return reach it. It must not return.
fn setExitHook(*u8 f) unsafe { cells()[5] = core.bitcast<int>(f); }

// setClockHook makes f (returning int) the monotonic clock, in
// nanoseconds: time.now, sleep and timeouts read it.
fn setClockHook(*u8 f) unsafe { cells()[6] = core.bitcast<int>(f); }

// setHeapGrowHook makes f (taking int n, returning *u8) give the heap a
// region of n bytes, aligned to a page, when it runs out (null: none).
fn setHeapGrowHook(*u8 f) unsafe { cells()[7] = core.bitcast<int>(f); }

// heapAdd gives the heap [p, p + n) to allocate from now on.
fn heapAdd(*u8 p, int n) unsafe {
    let h = mem.cast<int>(core.static<[48]int>("rt.efiheap"));
    h[0] = (core.bitcast<int>(p) + 15) & -16;
    h[1] = core.bitcast<int>(p) + n;
}

// ---------------------------------------------------------------- memory

// memory types (EFI_MEMORY_TYPE)
const RESERVED = 0;
const LOADER_CODE = 1;
const LOADER_DATA = 2;
const BOOT_SERVICES_CODE = 3;
const BOOT_SERVICES_DATA = 4;
const RUNTIME_SERVICES_CODE = 5;
const RUNTIME_SERVICES_DATA = 6;
const CONVENTIONAL = 7;
const UNUSABLE = 8;
const ACPI_RECLAIM = 9;
const ACPI_NVS = 10;
const MMIO = 11;
const MMIO_PORT_SPACE = 12;
const PAL_CODE = 13;
const PERSISTENT = 14;

struct MemoryDescriptor {
    int kind;
    int physicalStart;
    int virtualStart;
    int pages;
    int attribute;
}

struct MemoryMap {
    List<MemoryDescriptor> entries;
    int key;
}

type AllocatePagesFn = extern c fn(int, int, int, *int) : int;
type FreePagesFn = extern c fn(int, int) : int;
type GetMemoryMapFn = extern c fn(*int, *u8, *int, *int, *u32) : int;
type AllocatePoolFn = extern c fn(int, int, *int) : int;
type ExitBootServicesFn = extern c fn(*u8, int) : int;
type LocateProtocolFn = extern c fn(*u8, *u8, *int) : int;
type StallFn = extern c fn(int) : int;

// allocatePages takes pages 4 KiB pages anywhere, of memory type kind.
fn allocatePages(int pages, int kind = LOADER_DATA) : *u8 ! EfiError {
    needBoot()?;
    var int addr = 0;
    let st = unsafe { core.bitcast<AllocatePagesFn>(field(bootServices(), 40))(0, kind, pages, mem.addr(addr)) };
    check(st)?;
    unsafe { core.bitcast<*u8>(addr) }
}

// allocatePagesBelow takes pages ending at or below maxAddress (a
// processor's start-up code goes under 1 MiB).
fn allocatePagesBelow(int pages, int maxAddress, int kind = LOADER_DATA) : *u8 ! EfiError {
    needBoot()?;
    var int addr = maxAddress;
    let st = unsafe { core.bitcast<AllocatePagesFn>(field(bootServices(), 40))(1, kind, pages, mem.addr(addr)) };
    check(st)?;
    unsafe { core.bitcast<*u8>(addr) }
}

fn freePages(*u8 p, int pages) : void ! EfiError {
    needBoot()?;
    check(unsafe { core.bitcast<FreePagesFn>(field(bootServices(), 48))(core.bitcast<int>(p), pages) })?;
}

// RawMap is GetMemoryMap's buffer, read into MemoryMap after.
struct RawMap {
    *u8 buf;
    int size;
    int key;
    int descSize;
}

// rawMap reads the memory map into a buffer from the pool, allocated
// first so the map it reads stays current.
fn rawMap() : RawMap ! EfiError unsafe {
    let bs = bootServices();
    let getMap = core.bitcast<GetMemoryMapFn>(field(bs, 56));
    let pool = core.bitcast<AllocatePoolFn>(field(bs, 64));
    var int size = 0;
    var int key = 0;
    var int descSize = 0;
    var u32 version = 0;
    getMap(mem.addr(size), mem.null<u8>(), mem.addr(key), mem.addr(descSize), mem.addr(version));
    // room for the entries the allocation itself adds
    size += 8 * (descSize > 0 ? descSize : 48);
    var int buf = 0;
    check(pool(LOADER_DATA, size, mem.addr(buf)))?;
    check(getMap(mem.addr(size), core.bitcast<*u8>(buf), mem.addr(key), mem.addr(descSize), mem.addr(version)))?;
    RawMap { buf: core.bitcast<*u8>(buf), size: size, key: key, descSize: descSize }
}

fn readMap(view RawMap r) : MemoryMap unsafe {
    var List<MemoryDescriptor> es = [];
    var off = 0;
    while off + 40 <= r.size {
        let d = mem.offset(r.buf, off);
        let w = mem.cast<int>(d);
        ref es.push(MemoryDescriptor {
            kind: int(mem.cast<u32>(d)[0]),
            physicalStart: w[1],
            virtualStart: w[2],
            pages: w[3],
            attribute: w[4],
        });
        off += r.descSize;
    }
    MemoryMap { entries: es, key: r.key }
}

// memoryMap is the firmware's memory map now.
fn memoryMap() : MemoryMap ! EfiError {
    needBoot()?;
    let r = unsafe { rawMap()? };
    unsafe { readMap(r) }
}

// exitBootServices takes the machine from the firmware and returns the
// memory map it leaves. After it, the boot services are gone: output goes
// to the write hook or COM1, the heap has what it holds and what heapAdd
// or the grow hook gives it, and only the runtime services remain.
fn exitBootServices() : MemoryMap ! EfiError {
    needBoot()?;
    let ebs = unsafe { core.bitcast<ExitBootServicesFn>(field(bootServices(), 232)) };
    var tries = 0;
    loop {
        let r = unsafe { rawMap()? };
        let st = unsafe { ebs(imageHandle(), r.key) };
        if st == 0 {
            unsafe { cells()[2] = 0; }
            return unsafe { readMap(r) };
        }
        // the map changed between reading it and the call: read it again
        tries += 1;
        if tries >= 3 { return EfiError.Status(st); }
    }
}

// stall waits us microseconds with the boot services.
fn stall(int us) : void ! EfiError {
    needBoot()?;
    check(unsafe { core.bitcast<StallFn>(field(bootServices(), 248))(us) })?;
}

// ---------------------------------------------------------------- protocols and tables

struct Guid packed {
    u32 a;
    u16 b;
    u16 c;
    [8]u8 d;
}

// EFI_GRAPHICS_OUTPUT_PROTOCOL: 9042a9de-23dc-4a38-96fb-7aded080516a
const GOP_GUID = Guid { a: 0x9042a9de, b: 0x23dc, c: 0x4a38, d: [0x96, 0xfb, 0x7a, 0xde, 0xd0, 0x80, 0x51, 0x6a] };
// EFI_ACPI_20_TABLE_GUID: 8868e871-e4f1-11d3-bc22-0080c73c8881
const ACPI2_GUID = Guid { a: 0x8868e871, b: 0xe4f1, c: 0x11d3, d: [0xbc, 0x22, 0x00, 0x80, 0xc7, 0x3c, 0x88, 0x81] };

// locateProtocol is the first instance of a protocol's interface.
fn locateProtocol(view Guid g) : *u8 ! EfiError {
    needBoot()?;
    var Guid copy = g;
    var int iface = 0;
    let st = unsafe { core.bitcast<LocateProtocolFn>(field(bootServices(), 320))(mem.cast<u8>(mem.addr(copy)), mem.null<u8>(), mem.addr(iface)) };
    check(st)?;
    unsafe { core.bitcast<*u8>(iface) }
}

// configTable is the system table's configuration table for a GUID, or
// null. It stays valid after exitBootServices (ACPI's tables do).
fn configTable(view Guid g) : *u8? unsafe {
    let st = systemTable();
    if mem.isNull(st) || cells()[1] == 0 { return null; }
    let n = mem.cast<int>(mem.offset(st, 104))[0];
    let t = field(st, 112);
    var i = 0;
    while i < n {
        let e = mem.offset(t, 24 * i);
        let gw = mem.cast<int>(e);
        // compare the 16 bytes as two words
        var Guid copy = g;
        let cw = mem.cast<int>(mem.addr(copy));
        if gw[0] == cw[0] && gw[1] == cw[1] { return field(e, 16); }
        i += 1;
    }
    null
}

// acpiRsdp is the ACPI 2.0 root system description pointer, or null.
fn acpiRsdp() : *u8? unsafe { configTable(ACPI2_GUID) }

// Framebuffer is the screen the graphics output protocol set up: base is
// its linear memory, stride the pixels in one row, each 4 bytes; format
// 0 is red first (RGBX), 1 blue first (BGRX).
struct Framebuffer {
    *u8 base;
    int size;
    int width;
    int height;
    int stride;
    int format;
}

// framebuffer is the screen's linear framebuffer, in the mode the
// firmware set. It stays usable after exitBootServices.
fn framebuffer() : Framebuffer ! EfiError {
    let gop = locateProtocol(GOP_GUID)?;
    unsafe {
        let mode = field(gop, 24);
        let info = field(mode, 8);
        let iw = mem.cast<u32>(info);
        let format = int(iw[3]);
        if format > 1 { return EfiError.NotFound("a framebuffer with 32-bit pixels (the mode's format is {format})"); }
        Framebuffer {
            base: field(mode, 24),
            size: mem.cast<int>(mem.offset(mode, 32))[0],
            width: int(iw[1]),
            height: int(iw[2]),
            stride: int(iw[8]),
            format: format,
        }
    }
}

// ---------------------------------------------------------------- files

// EFI_LOADED_IMAGE_PROTOCOL: 5b1b31a1-9562-11d2-8e3f-00a0c969723b
const LOADED_IMAGE_GUID = Guid { a: 0x5b1b31a1, b: 0x9562, c: 0x11d2, d: [0x8e, 0x3f, 0x00, 0xa0, 0xc9, 0x69, 0x72, 0x3b] };
// EFI_SIMPLE_FILE_SYSTEM_PROTOCOL: 964e5b22-6459-11d2-8e39-00a0c969723b
const SIMPLE_FS_GUID = Guid { a: 0x964e5b22, b: 0x6459, c: 0x11d2, d: [0x8e, 0x39, 0x00, 0xa0, 0xc9, 0x69, 0x72, 0x3b] };

type HandleProtocolFn = extern c fn(*u8, *u8, *int) : int;
type OpenVolumeFn = extern c fn(*u8, *int) : int;
type FileOpenFn = extern c fn(*u8, *int, *u16, int, int) : int;
type FileCloseFn = extern c fn(*u8) : int;
type FileReadFn = extern c fn(*u8, *int, *u8) : int;
type FilePositionFn = extern c fn(*u8, int) : int;
type FileGetPositionFn = extern c fn(*u8, *int) : int;

// LoadedImage is where the firmware loaded the program: its first byte
// and size, and the device it came from.
struct LoadedImage {
    *u8 base;
    int size;
    *u8 device;
}

fn handleProtocol(*u8 handle, view Guid g) : *u8 ! EfiError {
    needBoot()?;
    var Guid copy = g;
    var int iface = 0;
    let st = unsafe { core.bitcast<HandleProtocolFn>(field(bootServices(), 152))(handle, mem.cast<u8>(mem.addr(copy)), mem.addr(iface)) };
    check(st)?;
    unsafe { core.bitcast<*u8>(iface) }
}

// loadedImage is the program's own image, as the firmware loaded it.
fn loadedImage() : LoadedImage ! EfiError {
    let li = handleProtocol(imageHandle(), LOADED_IMAGE_GUID)?;
    unsafe { LoadedImage { base: field(li, 64), size: mem.cast<int>(mem.offset(li, 72))[0], device: field(li, 24) } }
}

// readFile reads a whole file from the volume the program was loaded from
// (the EFI system partition, usually): path is from its root, with / or \
// between names ("osmium/initrd").
fn readFile(str path) : List<u8> ! EfiError {
    let li = loadedImage()?;
    let dev = li.device;
    let fsp = handleProtocol(dev, SIMPLE_FS_GUID)?;
    var List<u16> name = [];
    for ch in path.chars() {
        let c = ch.code();
        ref name.push(u16.wrap(c == 47 ? 92 : (c > 65535 ? 65533 : c)));
    }
    ref name.push(u16(0));
    unsafe {
        var int root = 0;
        check(core.bitcast<OpenVolumeFn>(field(fsp, 8))(fsp, mem.addr(root)))?;
        let r = core.bitcast<*u8>(root);
        defer core.bitcast<FileCloseFn>(field(r, 16))(r);
        var int fh = 0;
        let st = core.bitcast<FileOpenFn>(field(r, 8))(r, mem.addr(fh), mem.addr(name[0]), 1, 0);
        if st != 0 { return EfiError.NotFound(path); }
        let f = core.bitcast<*u8>(fh);
        defer core.bitcast<FileCloseFn>(field(f, 16))(f);
        // the size: the position at the end
        check(core.bitcast<FilePositionFn>(field(f, 56))(f, -1))?;
        var int size = 0;
        check(core.bitcast<FileGetPositionFn>(field(f, 48))(f, mem.addr(size)))?;
        check(core.bitcast<FilePositionFn>(field(f, 56))(f, 0))?;
        // one buffer of the file's size, read into in place: a list grown a
        // byte at a time doubled its way there, through blocks that add up
        // to some three times the file, all of them loader memory an
        // operating system reading its boot archive this way can't get back
        if size <= 0 { return List<u8>.new(); }
        let buf = mem.alloc<u8>(size);
        var done = 0;
        while done < size {
            var int n = size - done;
            let st2 = core.bitcast<FileReadFn>(field(f, 32))(f, mem.addr(n), mem.offset(buf, done));
            if st2 != 0 {
                mem.free(buf);
                check(st2)?;
            }
            if n == 0 { break; }
            done += n;
        }
        List<u8>.fromRaw(buf, done, size)
    }
}

// ---------------------------------------------------------------- hosted programs

// HOSTED_SIGNATURE is "BIHOST01": a HostedTable's first field.
const HOSTED_SIGNATURE = 3544425623529736514;

// HostedTable is what a loader that isn't UEFI firmware (an operating
// system written in Bismuth, starting a program built with --target uefi)
// passes as the entry's second argument instead of a system table: a
// first heap region, and hooks as setWriteHook and the rest take (0 for
// none). user is the loader's own, for the program (uefi.hosted().user).
// argc, argv and envp are the command line and environment as C has
// them (argv: argc pointers to NUL-terminated strings; envp: "NAME=value"
// strings, then a null pointer; 0 for none): args() and getenv read them.
struct HostedTable {
    int signature = HOSTED_SIGNATURE;
    int heapBase = 0;
    int heapSize = 0;
    int writeHook = 0;
    int readHook = 0;
    int exitHook = 0;
    int clockHook = 0;
    int growHook = 0;
    int user = 0;
    int argc = 0;
    int argv = 0;
    int envp = 0;
}

// hosted is the table a hosted loader passed, or null when the firmware
// started the program.
fn hosted() : *HostedTable? unsafe {
    if cells()[13] == 0 { return null; }
    mem.cast<HostedTable>(systemTable())
}
