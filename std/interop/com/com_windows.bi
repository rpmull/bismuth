// The COM runtime, from ole32.

@link("ole32") extern c fn CoInitializeEx(*u8 reserved, u32 model) : i32;
@link("ole32") extern c fn CoUninitialize();
@link("ole32") extern c fn CoCreateInstance(*Guid clsid, *u8 outer, u32 context, *Guid iid, **u8 out) : i32;
@link("ole32") extern c fn CoTaskMemFree(*u8 p);

const COINIT_MULTITHREADED = 0;
const CLSCTX_ALL = 23;
const RPC_E_CHANGED_MODE = -2147417850;   // 0x80010106: the thread is in another apartment

// create makes an object of class clsid and returns its iid interface.
fn create(Guid clsid, Guid iid, ref i32 hr) : *u8 unsafe {
    var c = clsid;
    var i = iid;
    var out = mem.null<u8>();
    hr = CoCreateInstance(mem.addr(c), mem.null<u8>(), u32(CLSCTX_ALL), mem.addr(i), mem.addr(out));
    out
}
