// The COM runtime, from ole32 and oleaut32: apartments, object creation,
// the task allocator, BSTRs and VARIANTs, and HRESULT message text.

import std.os.windows;

@link("ole32") extern c fn CoInitializeEx(*u8 reserved, u32 model) : i32;
@link("ole32") extern c fn CoUninitialize();
@link("ole32") extern c fn CoCreateInstance(*Guid clsid, *u8 outer, u32 context, *Guid iid, **u8 out) : i32;
@link("ole32") extern c fn CoTaskMemAlloc(u64 n) : *u8;
@link("ole32") extern c fn CoTaskMemRealloc(*u8 p, u64 n) : *u8;
@link("ole32") extern c fn CoTaskMemFree(*u8 p);
@link("ole32") extern c fn CoCreateGuid(*Guid out) : i32;
@link("oleaut32") extern c fn SysAllocStringLen(*u16 s, u32 n) : *u16;
@link("oleaut32") extern c fn SysFreeString(*u16 s);
@link("oleaut32") extern c fn SysStringLen(*u16 s) : u32;
@link("oleaut32") extern c fn VariantInit(*Variant v);
@link("oleaut32") extern c fn VariantClear(*Variant v) : i32;
@link("oleaut32") extern c fn VariantCopy(*Variant dst, *Variant src) : i32;
@link("oleaut32") extern c fn VariantChangeType(*Variant dst, *Variant src, u16 flags, u16 vt) : i32;
@link("kernel32") @cname("FormatMessageW") extern c fn comFormatMessageW(u32 flags, *u8 source, u32 id, u32 lang, *u16 buf, u32 size, *u8 args) : u32;

// CoInitializeEx models
const COINIT_MULTITHREADED = 0;
const COINIT_APARTMENTTHREADED = 2;
const COINIT_DISABLE_OLE1DDE = 4;

// CLSCTX: where an object may run
const CLSCTX_INPROC_SERVER = 1;
const CLSCTX_INPROC_HANDLER = 2;
const CLSCTX_LOCAL_SERVER = 4;
const CLSCTX_REMOTE_SERVER = 16;
const CLSCTX_ALL = 23;

// init joins this thread to an apartment (CoInitializeEx): the
// multithreaded one by default. S_FALSE (already joined) succeeds too;
// either way a CoUninitialize is owed. RPC_E_CHANGED_MODE means the thread
// is in the other kind already, which also works for most calls.
fn init(int model = COINIT_MULTITHREADED) : void ! HrError unsafe {
    check(CoInitializeEx(mem.null<u8>(), u32.wrap(model)), "CoInitializeEx")?;
}

// create makes an object of class clsid and returns its iid interface;
// hr says how it went. context is a CLSCTX mask: in-process servers, local
// servers, or (the default) any.
fn create(Guid clsid, Guid iid, ref i32 hr, int context = CLSCTX_ALL) : *u8 unsafe {
    var c = clsid;
    var i = iid;
    var out = mem.null<u8>();
    hr = CoCreateInstance(mem.addr(c), mem.null<u8>(), u32.wrap(context), mem.addr(i), mem.addr(out));
    out
}

// newObject is create as a Ptr, with an HrError when it fails.
fn newObject(Guid clsid, Guid iid, int context = CLSCTX_ALL) : Ptr ! HrError unsafe {
    var i32 hr = 0;
    let p = create(clsid, iid, ref hr, context);
    if hr < 0 { return HrError { call: "CoCreateInstance {clsid}", hr: hr }; }
    Ptr.attach(p)
}

// newGuid is a fresh GUID (CoCreateGuid: random, version 4).
fn newGuid() : Guid unsafe {
    var g = GUID_NULL;
    CoCreateGuid(mem.addr(g));
    g
}

// ---------------------------------------------------------------- the task allocator

// taskAlloc is n zeroed Ts from the COM task allocator, the memory COM
// hands across calls (out-parameter arrays and strings): free it with
// CoTaskMemFree. Null when there is no memory.
fn taskAlloc<T>(int n) : *T unsafe {
    let bytes = max(n, 1) * mem.size<T>();
    let p = CoTaskMemAlloc(u64(bytes));
    if !mem.isNull(p) { mem.zero(p, bytes); }
    mem.cast<T>(p)
}

// takeString reads a NUL-terminated UTF-16 string the task allocator
// holds (an out parameter's) and frees it; null gives "".
fn takeString(*u16 p) : str unsafe {
    if mem.isNull(p) { return ""; }
    let s = windows.fromWideZ(p);
    CoTaskMemFree(mem.cast<u8>(p));
    s
}

// taskString is s as a NUL-terminated UTF-16 string in task memory, to
// hand to a callee that frees it.
fn taskString(view str s) : *u16 unsafe {
    let w = windows.wide(s);
    let p = taskAlloc<u16>(w.len());
    if mem.isNull(p) { return p; }
    mem.copy(mem.cast<u8>(p), mem.cast<u8>(w.asSlice().data()), w.len() * 2);
    p
}

// ---------------------------------------------------------------- BSTR

// bstr is s as a BSTR (SysAllocStringLen); free it with freeBstr, or give
// it to a callee that takes ownership.
fn bstr(view str s) : *u16 unsafe {
    let w = windows.toUtf16(s);
    SysAllocStringLen(w.asSlice().data(), u32.wrap(w.len()))
}

// fromBstr reads a BSTR (all of it: a BSTR may hold NULs); null is "".
fn fromBstr(*u16 b) : str unsafe {
    if mem.isNull(b) { return ""; }
    windows.fromWide(b, int(SysStringLen(b)))
}

// freeBstr frees a BSTR (null is fine).
fn freeBstr(*u16 b) unsafe { SysFreeString(b); }

// ---------------------------------------------------------------- VARIANT

// VARTYPEs
const VT_EMPTY = 0;
const VT_NULL = 1;
const VT_I2 = 2;
const VT_I4 = 3;
const VT_R4 = 4;
const VT_R8 = 5;
const VT_CY = 6;
const VT_DATE = 7;
const VT_BSTR = 8;
const VT_DISPATCH = 9;
const VT_ERROR = 10;
const VT_BOOL = 11;
const VT_VARIANT = 12;
const VT_UNKNOWN = 13;
const VT_DECIMAL = 14;
const VT_I1 = 16;
const VT_UI1 = 17;
const VT_UI2 = 18;
const VT_UI4 = 19;
const VT_I8 = 20;
const VT_UI8 = 21;
const VT_INT = 22;
const VT_UINT = 23;
const VT_ARRAY = 8192;
const VT_BYREF = 16384;

// VariantChangeType flags
const VARIANT_NOVALUEPROP = 1;
const VARIANT_ALPHABOOL = 2;

// Variant is a VARIANT (oleaut32.h), 24 bytes: its type (vt) and a value
// in the 16 bytes after it. It owns what it holds (a BSTR, an interface
// reference) until clear(), which every Variant that may hold one needs;
// a copy of the struct is the same value, not a new one (copy() makes
// that). Pass one to a method as mem.addr(v).
struct Variant {
    u16 vt = 0;
    u16 reserved1 = 0;
    u16 reserved2 = 0;
    u16 reserved3 = 0;
    u64 lo = 0;     // the value (llVal, bstrVal, punkVal, ...)
    u64 hi = 0;     // the record pointer of a VT_RECORD, the rest of a DECIMAL
}

comptime assert sizeof(Variant) == 24;

impl Variant {
    fn empty() : Variant { Variant {} }

    // ofBool is VT_BOOL: VARIANT_TRUE (-1) or VARIANT_FALSE (0).
    fn ofBool(bool b) : Variant { Variant { vt: u16(VT_BOOL), lo: b ? u64(65535) : u64(0) } }

    fn ofI4(i32 v) : Variant { Variant { vt: u16(VT_I4), lo: u64(u32.wrap(int(v))) } }

    fn ofU4(u32 v) : Variant { Variant { vt: u16(VT_UI4), lo: u64(v) } }

    fn ofI8(i64 v) : Variant { Variant { vt: u16(VT_I8), lo: u64.wrap(v) } }

    fn ofU8(u64 v) : Variant { Variant { vt: u16(VT_UI8), lo: v } }

    fn ofF64(f64 v) : Variant { Variant { vt: u16(VT_R8), lo: unsafe { core.bitcast<u64>(v) } } }

    // ofStr is VT_BSTR, holding a new BSTR of s.
    fn ofStr(view str s) : Variant { Variant { vt: u16(VT_BSTR), lo: unsafe { u64.wrap(core.bitcast<int>(bstr(s))) } } }

    // ofUnknown is VT_UNKNOWN, holding a new reference to obj.
    fn ofUnknown(*u8 obj) : Variant unsafe {
        addRef(obj);
        Variant { vt: u16(VT_UNKNOWN), lo: u64.wrap(core.bitcast<int>(obj)) }
    }

    // kind is the VARTYPE (VT_I4, ...).
    fn kind(view self) : int { int(self.vt) }

    fn isEmpty(view self) : bool { int(self.vt) == VT_EMPTY }

    // asBool is a VT_BOOL's value, or null for another type.
    fn asBool(view self) : bool? {
        if int(self.vt) != VT_BOOL { return null; }
        (self.lo & u64(65535)) != u64(0)
    }

    // asInt is the value of any integer type (VT_I1 to VT_UI8, VT_INT,
    // VT_UINT, VT_ERROR), or null for another type. A VT_UI8 past
    // i64.max comes back negative.
    fn asInt(view self) : int? unsafe {
        var v = self.lo;
        let p = mem.cast<u8>(mem.addr(v));
        match int(self.vt) {
            VT_I1 => int(mem.cast<i8>(p)[0]),
            VT_UI1 => int(p[0]),
            VT_I2 => int(mem.cast<i16>(p)[0]),
            VT_UI2 => int(mem.cast<u16>(p)[0]),
            VT_I4 => int(mem.cast<i32>(p)[0]),
            VT_INT => int(mem.cast<i32>(p)[0]),
            VT_ERROR => int(mem.cast<i32>(p)[0]),
            VT_UI4 => int(mem.cast<u32>(p)[0]),
            VT_UINT => int(mem.cast<u32>(p)[0]),
            VT_I8 => mem.cast<int>(p)[0],
            VT_UI8 => mem.cast<int>(p)[0],
            _ => null,
        }
    }

    // asF64 is a VT_R8 or VT_R4's value, or null for another type.
    fn asF64(view self) : f64? unsafe {
        var v = self.lo;
        let p = mem.cast<u8>(mem.addr(v));
        match int(self.vt) {
            VT_R8 => mem.cast<f64>(p)[0],
            VT_R4 => f64(mem.cast<f32>(p)[0]),
            _ => null,
        }
    }

    // asStr is a VT_BSTR's text, or null for another type.
    fn asStr(view self) : str? unsafe {
        if int(self.vt) != VT_BSTR { return null; }
        fromBstr(core.bitcast<*u16>(int(self.lo)))
    }

    // asUnknown is a VT_UNKNOWN or VT_DISPATCH's object, still owned by
    // the Variant (AddRef to keep it); null for another type.
    fn asUnknown(view self) : *u8 unsafe {
        let k = int(self.vt);
        if k != VT_UNKNOWN && k != VT_DISPATCH { return mem.null<u8>(); }
        core.bitcast<*u8>(int(self.lo))
    }

    // clear frees what the Variant holds (VariantClear) and leaves it
    // VT_EMPTY.
    fn clear(ref self) unsafe {
        VariantClear(mem.addr(self));
        self.vt = 0;
        self.lo = 0;
        self.hi = 0;
    }

    // copy is a deep copy (VariantCopy): a new BSTR, an AddRef'd object.
    fn copy(view self) : Variant ! HrError unsafe {
        var src = self;
        var out = Variant {};
        check(VariantCopy(mem.addr(out), mem.addr(src)), "VariantCopy")?;
        out
    }

    // convert is the value as another VARTYPE (VariantChangeType, with the
    // user's locale): VT_I4 42 to VT_BSTR is "42"; flags as
    // VARIANT_ALPHABOOL.
    fn convert(view self, int vt, int flags = 0) : Variant ! HrError unsafe {
        var src = self;
        var out = Variant {};
        check(VariantChangeType(mem.addr(out), mem.addr(src), u16.wrap(flags), u16.wrap(vt)), "VariantChangeType {vt}")?;
        out
    }

    // text is the value converted to a string (convert to VT_BSTR, read).
    fn text(view self) : str ! HrError unsafe {
        var b = self.convert(VT_BSTR, VARIANT_ALPHABOOL)?;
        let s = b.asStr() ?? "";
        ref b.clear();
        s
    }
}

// ---------------------------------------------------------------- messages

// sysMessage is FormatMessageW's text for an HRESULT, trimmed; "" when the
// system has none.
fn sysMessage(i32 hr) : str unsafe {
    var [512]u16 buf;
    let p = mem.cast<u16>(mem.addr(buf));
    // FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS, default language
    let n = int(comFormatMessageW(4608, mem.null<u8>(), u32.wrap(int(hr)), 0, p, 512, mem.null<u8>()));
    n == 0 ? "" : windows.fromWide(p, n).trimEnd()
}

// lastErrorHr is GetLastError as an HRESULT (fromWin32).
fn lastErrorHr() : i32 unsafe { fromWin32(int(windows.GetLastError())) }
