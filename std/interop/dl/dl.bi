// dl: shared libraries loaded at run time, and the addresses of the C
// functions in them. Call one through an `extern c fn` type:
//
//     let lib = dl.open("libvulkan.so.1") ?? panic("no Vulkan");
//     type GetVersion = extern c fn(*u32) : i32;
//     unsafe {
//         let f = core.bitcast<GetVersion>(lib.sym("vkEnumerateInstanceVersion"));
//         var u32 v = 0;
//         f(mem.addr(v));
//     }
//
// The OS-specific halves are dl_unix.bi (dlopen), dl_windows.bi
// (LoadLibraryW) and dl_osmium.bi (no loader yet: open returns null).

struct Lib {
    *u8 handle;
}

// open loads a shared library by file name or path, or returns null.
fn open(str name) : Lib? unsafe {
    let h = sysOpen(name);
    if mem.isNull(h) { return null; }
    Lib { handle: h }
}

// c is the C runtime this program already links: libc.so.6 on Linux,
// libSystem on macOS, ucrtbase.dll on Windows.
fn c() : Lib unsafe { Lib { handle: sysOpen(CRT) } }

impl Lib {
    // sym returns the address of an exported symbol, or a null pointer.
    fn sym(view self, str name) : *u8 unsafe { sysSym(self.handle, name) }

    fn has(view self, str name) : bool unsafe { !mem.isNull(sysSym(self.handle, name)) }

    fn close(view self) unsafe { sysClose(self.handle); }
}
