// com: calling COM objects (Windows' component model, and C++ objects of
// the same shape) through their vtables, and making objects of that shape
// in Bismuth. A method is an `extern c fn` (or `extern com fn` when it
// returns a struct) whose first parameter is the object:
//
//     type GetBufferSize = extern c fn(*u8, *u32) : i32;
//     var u32 frames = 0;
//     let GetBufferSize f = com.method(client, 4);
//     com.check(f(client, mem.addr(frames)), "GetBufferSize")?;
//
// Every COM interface starts with IUnknown: QueryInterface (slot 0),
// AddRef (1) and Release (2). This file is the part that works on every
// OS: GUIDs (text both ways), reference counting, HRESULTs, and objects
// whose vtables Bismuth provides (implement, delegate). com_windows.bi
// adds the COM runtime from ole32 and oleaut32: CoInitializeEx,
// CoCreateInstance, the task allocator, BSTRs, VARIANTs and HRESULT
// message text. WinRT is std.interop.winrt.

// Guid is a GUID (an IID or CLSID) as COM lays it out: Data1 to Data3
// little-endian in memory, Data4 as written. `==` compares them; it prints
// as Windows writes one, {6B29FC40-CA47-1067-B31D-00DD010662DA}, and
// {g:x} in lowercase.
struct Guid {
    u32 a;
    u16 b;
    u16 c;
    [8]u8 d;

    // str is the registry form: braces, uppercase (StringFromGUID2).
    fn str(view self) : str {
        var b = StrBuf.withCapacity(38);
        self.writeTo(ref b, true, true);
        ref b.take()
    }

    // lower is the form WinRT type signatures use: braces, lowercase.
    fn lower(view self) : str {
        var b = StrBuf.withCapacity(38);
        self.writeTo(ref b, false, true);
        ref b.take()
    }

    fn format(view self, ref StrBuf b, str spec) { self.writeTo(ref b, spec != "x", true); }

    // isNull reports whether this is GUID_NULL (all zeros).
    fn isNull(view self) : bool {
        var acc = int(self.a) | int(self.b) | int(self.c);
        for i in 0..8 { acc = acc | int(self.d[i]); }
        acc == 0
    }

    // bytes is the GUID's 16 bytes in memory order (Data1 to Data3
    // little-endian), as a .NET Guid.ToByteArray gives them.
    fn bytes(view self) : List<u8> {
        var out = List<u8>.withCapacity(16);
        for i in 0..4 { ref out.push(u8((int(self.a) >> (i * 8)) & 255)); }
        for i in 0..2 { ref out.push(u8((int(self.b) >> (i * 8)) & 255)); }
        for i in 0..2 { ref out.push(u8((int(self.c) >> (i * 8)) & 255)); }
        for i in 0..8 { ref out.push(self.d[i]); }
        out
    }

    priv fn writeTo(view self, ref StrBuf b, bool upper, bool braces) {
        if braces { ref b.writeByte(123); }
        hexDigits(ref b, int(self.a), 8, upper);
        ref b.writeByte(45);
        hexDigits(ref b, int(self.b), 4, upper);
        ref b.writeByte(45);
        hexDigits(ref b, int(self.c), 4, upper);
        ref b.writeByte(45);
        for i in 0..8 {
            if i == 2 { ref b.writeByte(45); }
            hexDigits(ref b, int(self.d[i]), 2, upper);
        }
        if braces { ref b.writeByte(125); }
    }
}

fn hexDigits(ref StrBuf b, int v, int n, bool upper) {
    var i = n - 1;
    while i >= 0 {
        let x = (v >> (i * 4)) & 15;
        ref b.writeByte(u8(x < 10 ? 48 + x : (upper ? 55 : 87) + x));
        i -= 1;
    }
}

// guid builds {a-b-c-d0d1-d2d3d4d5d6d7}.
fn guid(u32 a, u16 b, u16 c, u8 d0, u8 d1, u8 d2, u8 d3, u8 d4, u8 d5, u8 d6, u8 d7) : Guid {
    Guid { a: a, b: b, c: c, d: [d0, d1, d2, d3, d4, d5, d6, d7] }
}

// parseGuid reads a GUID written as 6B29FC40-CA47-1067-B31D-00DD010662DA,
// in braces or not, in either case.
fn parseGuid(view str s) : Guid ! ParseError {
    var t = s;
    if t.startsWith("\{") && t.endsWith("\}") { t = t.sub(1, t.len() - 1); }
    if t.len() != 36 { return ParseError.Invalid(s); }
    var List<int> nib = [];
    for i in 0..36 {
        let c = int(t.byteAt(i));
        if i == 8 || i == 13 || i == 18 || i == 23 {
            if c != 45 { return ParseError.Invalid(s); }
            continue;
        }
        if c >= 48 && c <= 57 {
            ref nib.push(c - 48);
        } else if c >= 97 && c <= 102 {
            ref nib.push(c - 87);
        } else if c >= 65 && c <= 70 {
            ref nib.push(c - 55);
        } else {
            return ParseError.Invalid(s);
        }
    }
    var a = 0;
    for i in 0..8 { a = (a << 4) | nib[i]; }
    var b = 0;
    for i in 8..12 { b = (b << 4) | nib[i]; }
    var c = 0;
    for i in 12..16 { c = (c << 4) | nib[i]; }
    var [8]u8 d;
    for i in 0..8 { d[i] = u8(nib[16 + i * 2] * 16 + nib[17 + i * 2]); }
    Guid { a: u32(a), b: u16(b), c: u16(c), d: d }
}

// guidFromBytes reads 16 bytes in memory order (the inverse of bytes()).
fn guidFromBytes(view List<u8> b) : Guid ! ParseError {
    if b.len() != 16 { return ParseError.Invalid("{b.len()} bytes, not 16"); }
    let a = int(b[0]) | (int(b[1]) << 8) | (int(b[2]) << 16) | (int(b[3]) << 24);
    var [8]u8 d;
    for i in 0..8 { d[i] = b[8 + i]; }
    Guid { a: u32(a), b: u16(int(b[4]) | (int(b[5]) << 8)), c: u16(int(b[6]) | (int(b[7]) << 8)), d: d }
}

// The interfaces every object is asked for.
const GUID_NULL = Guid { a: 0, b: 0, c: 0, d: [0, 0, 0, 0, 0, 0, 0, 0] };
// IUnknown {00000000-0000-0000-C000-000000000046}
const IID_IUNKNOWN = Guid { a: 0, b: 0, c: 0, d: [192, 0, 0, 0, 0, 0, 0, 70] };
// IAgileObject {94EA2B94-E9CC-49E0-C0FF-EE64CA8F5B90}: callable from any thread, no marshaling
const IID_IAGILEOBJECT = Guid { a: 2498374548, b: 59852, c: 18912, d: [192, 255, 238, 100, 202, 143, 91, 144] };
// IInspectable {AF86E2E0-B12D-4C6A-9C5A-D7AA65101E90}: every WinRT object
const IID_IINSPECTABLE = Guid { a: 2944852704, b: 45357, c: 19562, d: [156, 90, 215, 170, 101, 16, 30, 144] };
// IMarshal {00000003-0000-0000-C000-000000000046}
const IID_IMARSHAL = Guid { a: 3, b: 0, c: 0, d: [192, 0, 0, 0, 0, 0, 0, 70] };
// IClassFactory {00000001-0000-0000-C000-000000000046}
const IID_ICLASSFACTORY = Guid { a: 1, b: 0, c: 0, d: [192, 0, 0, 0, 0, 0, 0, 70] };

// ---------------------------------------------------------------- calling objects

type QueryInterfaceFn = extern c fn(*u8, *Guid, **u8) : i32;
type RefFn = extern c fn(*u8) : u32;

// method returns slot i of a COM object's vtable as a function value.
fn method<T>(*u8 obj, int i) : T unsafe {
    let vtbl = mem.cast<*u8>(obj)[0];
    core.bitcast<T>(mem.cast<*u8>(vtbl)[i])
}

// addRef calls IUnknown::AddRef, if obj is not null, and returns the
// count it reports (for debugging only: COM promises nothing about it).
fn addRef(*u8 obj) : int unsafe {
    if mem.isNull(obj) { return 0; }
    let RefFn f = method(obj, 1);
    int(f(obj))
}

// release calls IUnknown::Release, if obj is not null.
fn release(*u8 obj) unsafe {
    if mem.isNull(obj) { return; }
    let RefFn f = method(obj, 2);
    f(obj);
}

// releaseCount is release returning the count Release reports.
fn releaseCount(*u8 obj) : int unsafe {
    if mem.isNull(obj) { return 0; }
    let RefFn f = method(obj, 2);
    int(f(obj))
}

// query calls IUnknown::QueryInterface: the object's iid interface, or a
// null pointer.
fn query(*u8 obj, Guid iid) : *u8 unsafe {
    var out = mem.null<u8>();
    if mem.isNull(obj) || queryHr(obj, iid, ref out) < 0 { return mem.null<u8>(); }
    out
}

// queryHr calls QueryInterface and returns its HRESULT; out is the
// interface (AddRef'd) or null.
fn queryHr(*u8 obj, Guid iid, ref *u8 out) : i32 unsafe {
    var id = iid;
    var p = mem.null<u8>();
    let QueryInterfaceFn qi = method(obj, 0);
    let hr = qi(obj, mem.addr(id), mem.addr(p));
    out = hr < 0 ? mem.null<u8>() : p;
    hr
}

// cast is query with the reason it failed: E_NOINTERFACE, or E_POINTER
// for a null object.
fn cast(*u8 obj, Guid iid) : *u8 ! HrError unsafe {
    if mem.isNull(obj) { return HrError { call: "QueryInterface {iid}", hr: E_POINTER }; }
    var out = mem.null<u8>();
    let hr = queryHr(obj, iid, ref out);
    if hr < 0 { return HrError { call: "QueryInterface {iid}", hr: hr }; }
    if mem.isNull(out) { return HrError { call: "QueryInterface {iid}", hr: E_NOINTERFACE }; }
    out
}

// Ptr owns one reference to a COM object: copies AddRef, the last one to
// go Releases, so `defer` and early returns need no release calls.
//
//     let dev = com.Ptr.attach(rawFromAnOutParameter);
//     let dxgi = dev.cast(iidDxgiDevice)?;       // another Ptr
//     let GetAdapter f = dxgi.method(7);
//     f(dxgi.raw(), mem.addr(out));
struct Ptr {
    priv *u8 p;

    // attach takes over a reference the caller holds (an out parameter's).
    fn attach(*u8 p) : Ptr { Ptr { p: p } }

    // borrow takes a new reference (AddRef) to an object someone else owns.
    fn borrow(*u8 p) : Ptr unsafe {
        addRef(p);
        Ptr { p: p }
    }

    fn none() : Ptr { Ptr { p: mem.null<u8>() } }

    // raw is the interface pointer, still owned by this Ptr.
    fn raw(view self) : *u8 { self.p }

    fn isNull(view self) : bool { mem.isNull(self.p) }

    // detach hands the reference to the caller (to return through an out
    // parameter, say); this Ptr is left null.
    fn detach(ref self) : *u8 {
        let p = self.p;
        self.p = mem.null<u8>();
        p
    }

    // method is slot i of the object's vtable (null objects panic).
    fn method<T>(view self, int i) : T unsafe {
        if mem.isNull(self.p) { panic("com.Ptr.method on a null object"); }
        method<T>(self.p, i)
    }

    // cast is QueryInterface for iid.
    fn cast(view self, Guid iid) : Ptr ! HrError { Ptr { p: unsafe { cast(self.p, iid)? } } }

    // query is QueryInterface for iid, or a null Ptr.
    fn query(view self, Guid iid) : Ptr { Ptr { p: unsafe { mem.isNull(self.p) ? mem.null<u8>() : query(self.p, iid) } } }

    fn clone(view self) : Ptr unsafe {
        addRef(self.p);
        Ptr { p: self.p }
    }

    fn drop(ref self) unsafe {
        release(self.p);
        self.p = mem.null<u8>();
    }

    fn format(view self, ref StrBuf b, str spec) { ref b.write(unsafe { "com.Ptr({core.bitcast<int>(self.p):x})" }); }
}

// ---------------------------------------------------------------- HRESULTs

const S_OK = 0;
const S_FALSE = 1;
const E_NOTIMPL = -2147467263;              // 0x80004001
const E_NOINTERFACE = -2147467262;          // 0x80004002
const E_POINTER = -2147467261;              // 0x80004003
const E_ABORT = -2147467260;                // 0x80004004
const E_FAIL = -2147467259;                 // 0x80004005
const E_UNEXPECTED = -2147418113;           // 0x8000FFFF
const E_ACCESSDENIED = -2147024891;         // 0x80070005
const E_HANDLE = -2147024890;               // 0x80070006
const E_OUTOFMEMORY = -2147024882;          // 0x8007000E
const E_INVALIDARG = -2147024809;           // 0x80070057
const E_BOUNDS = -2147483637;               // 0x8000000B
const E_CHANGED_STATE = -2147483636;        // 0x8000000C
const E_ILLEGAL_METHOD_CALL = -2147483634;  // 0x8000000E
const RO_E_CLOSED = -2147483629;            // 0x80000013
const CLASS_E_NOAGGREGATION = -2147221232;  // 0x80040110
const CLASS_E_CLASSNOTAVAILABLE = -2147221231;  // 0x80040111
const REGDB_E_CLASSNOTREG = -2147221164;    // 0x80040154
const CO_E_NOTINITIALIZED = -2147221008;    // 0x800401F0
const RPC_E_CHANGED_MODE = -2147417850;     // 0x80010106: the thread is in another apartment
const RPC_E_WRONG_THREAD = -2147417842;     // 0x8001010E

// failed reports whether an HRESULT is an error.
fn failed(i32 hr) : bool { hr < 0 }

// succeeded reports whether it is not (S_OK, S_FALSE, ...).
fn succeeded(i32 hr) : bool { hr >= 0 }

// hex is an HRESULT as Windows prints it: 0x80070490.
fn hex(i32 hr) : str { "0x{u32.wrap(hr):hex}" }

// fromWin32 is HRESULT_FROM_WIN32: a GetLastError code as an HRESULT
// (0x8007xxxx; 0 stays S_OK).
fn fromWin32(int code) : i32 { code <= 0 ? i32.wrap(code) : i32.wrap((code & 65535) | 2147942400) }

// hrName is the symbol for the HRESULTs above (and S_OK, S_FALSE):
// "E_NOINTERFACE"; "" for others.
fn hrName(i32 hr) : str {
    match int(hr) {
        S_OK => "S_OK",
        S_FALSE => "S_FALSE",
        E_NOTIMPL => "E_NOTIMPL",
        E_NOINTERFACE => "E_NOINTERFACE",
        E_POINTER => "E_POINTER",
        E_ABORT => "E_ABORT",
        E_FAIL => "E_FAIL",
        E_UNEXPECTED => "E_UNEXPECTED",
        E_ACCESSDENIED => "E_ACCESSDENIED",
        E_HANDLE => "E_HANDLE",
        E_OUTOFMEMORY => "E_OUTOFMEMORY",
        E_INVALIDARG => "E_INVALIDARG",
        E_BOUNDS => "E_BOUNDS",
        E_CHANGED_STATE => "E_CHANGED_STATE",
        E_ILLEGAL_METHOD_CALL => "E_ILLEGAL_METHOD_CALL",
        RO_E_CLOSED => "RO_E_CLOSED",
        CLASS_E_NOAGGREGATION => "CLASS_E_NOAGGREGATION",
        CLASS_E_CLASSNOTAVAILABLE => "CLASS_E_CLASSNOTAVAILABLE",
        REGDB_E_CLASSNOTREG => "REGDB_E_CLASSNOTREG",
        CO_E_NOTINITIALIZED => "CO_E_NOTINITIALIZED",
        RPC_E_CHANGED_MODE => "RPC_E_CHANGED_MODE",
        RPC_E_WRONG_THREAD => "RPC_E_WRONG_THREAD",
        _ => "",
    }
}

// message is the system's text for an HRESULT, without the line break it
// ends in ("No such interface supported"), from FormatMessageW; "" where
// the system has none, and on other OSes.
fn message(i32 hr) : str { sysMessage(hr) }

// hrText is an HRESULT as windows-rs prints its errors: the message and
// the code, "Access is denied. (0x80070005)"; the code alone where there
// is no message.
fn hrText(i32 hr) : str {
    let m = message(hr);
    m.isEmpty() ? hex(hr) : "{m} ({hex(hr)})"
}

// HrError is a failed COM call: what was called and its HRESULT.
struct HrError {
    str call;
    i32 hr;

    fn message(view self) : str { message(self.hr) }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("{self.call}: {hrText(self.hr)}"); }
}

// check turns a failed HRESULT into an HrError naming call; S_OK, S_FALSE
// and other successes pass.
fn check(i32 hr, str call) : void ! HrError {
    if hr < 0 { return HrError { call: call, hr: hr }; }
}

// ---------------------------------------------------------------- objects made here

// implement makes a COM object in Bismuth: its vtable is IUnknown's three
// methods, which this module provides, then `methods` (addresses of
// `export c fn`s, from core.fnAddr) from slot 3 on. Each method takes the
// object as its first parameter and reaches `state` with state<T>(obj).
// QueryInterface answers IUnknown, IAgileObject and each of `iids` with
// the object itself (one vtable serves them all, so they must be one
// interface and the ones it derives from); AddRef and Release count
// atomically, and the last Release drops the state and frees the object.
// The caller holds the one reference the object starts with.
//
//     struct Counter { Atomic<int> calls; }
//     export c fn counterInvoke(*u8 this, *u8 sender, *u8 args) : i32 {
//         unsafe { com.state<Counter>(this)[0].calls.add(1); }
//         i32(com.S_OK)
//     }
//     let h = com.implement([iidHandler], [core.fnAddr(counterInvoke)], Counter { calls: Atomic<int>(0) });
//
// Agile objects may be called on any thread, at once: what the state
// holds must be safe for that (Atomic, Mutex, Chan, ...).
fn implement<T>(view List<Guid> iids, view List<*u8> methods, T state) : *u8 unsafe {
    makeObject<T>(iids, methods, state, (*u8 o, *u8 a, *u8 b) => i32(E_NOTIMPL))
}

fn makeObject<T>(view List<Guid> iids, view List<*u8> methods, T state, fn(*u8, *u8, *u8) : i32 call) : *u8 unsafe {
    let n = methods.len() + 3;
    let vt = mem.alloc<*u8>(n);
    vt[0] = core.fnAddr(bicComQueryInterface);
    vt[1] = core.fnAddr(bicComAddRef);
    vt[2] = core.fnAddr(bicComRelease);
    for i, m in methods { vt[i + 3] = m; }
    let ids = mem.alloc<Guid>(max(iids.len(), 1));
    for i, g in iids { ids[i] = g; }
    let b = mem.alloc<ObjectBox<T>>(1);
    mem.write(b, 0, ObjectBox<T> {
        head: ObjectHead {
            vtbl: mem.cast<u8>(vt),
            refs: 1,
            iids: ids,
            niids: iids.len(),
            free: (*u8 p) => freeObject<T>(p),
            call: call,
        },
        state: state,
    });
    mem.cast<u8>(b)
}

// state is the state of an object implement<T> (or delegate<T>) made. T
// must be the type it was made with.
fn state<T>(*u8 obj) : *T unsafe { mem.addr(mem.cast<ObjectBox<T>>(obj)[0].state) }

// refs is the reference count of an object implement made, for tests.
fn refs(*u8 obj) : int unsafe { core.atomicLoad(mem.addr(mem.cast<ObjectHead>(obj)[0].refs)) }

// delegate makes the common one-method object: a WinRT delegate or event
// handler (TypedEventHandler, EventHandler, an async Completed handler),
// whose Invoke at slot 3 takes two pointer-sized arguments (sender and
// args, or an operation and its status) and returns an HRESULT. invoke is
// called with a copy of state and both arguments, as they come: borrowed,
// so AddRef what is kept. iid is the delegate's (parameterized)
// interface; winrt.pinterfaceIid computes those. It may be called on any
// thread.
fn delegate<T>(Guid iid, T state, fn(T, *u8, *u8) : i32 invoke) : *u8 unsafe {
    makeObject<DelegateState<T>>([iid], [core.fnAddr(bicComDelegateInvoke)], DelegateState<T> { state: state, invoke: invoke }, (*u8 o, *u8 a, *u8 b) => callDelegate<T>(o, a, b))
}

// ObjectHead starts every object implement makes; the vtable pointer
// first, where COM looks for it.
struct ObjectHead {
    *u8 vtbl;
    int refs;
    *Guid iids;
    int niids;
    fn(*u8) free;
    // what Invoke (slot 3) calls, for delegate's objects
    fn(*u8, *u8, *u8) : i32 call;
}

struct ObjectBox<T> {
    ObjectHead head;
    T state;
}

struct DelegateState<T> {
    T state;
    fn(T, *u8, *u8) : i32 invoke;
}

fn freeObject<T>(*u8 p) unsafe {
    let b = mem.cast<ObjectBox<T>>(p);
    mem.free(mem.cast<*u8>(b[0].head.vtbl));
    mem.free(b[0].head.iids);
    mem.drop(b, 0);
    mem.free(b);
}

fn callDelegate<T>(*u8 obj, *u8 a, *u8 b) : i32 unsafe {
    let d = state<DelegateState<T>>(obj);
    let f = d[0].invoke;
    f(d[0].state, a, b)
}

export c fn bicComQueryInterface(*u8 obj, *Guid riid, **u8 out) : i32 unsafe {
    if mem.isNull(out) { return i32(E_POINTER); }
    if mem.isNull(riid) {
        out[0] = mem.null<u8>();
        return i32(E_POINTER);
    }
    let h = mem.cast<ObjectHead>(obj);
    let want = riid[0];
    var found = want == IID_IUNKNOWN || want == IID_IAGILEOBJECT;
    var i = 0;
    while !found && i < h[0].niids {
        found = h[0].iids[i] == want;
        i += 1;
    }
    if !found {
        out[0] = mem.null<u8>();
        return i32(E_NOINTERFACE);
    }
    core.atomicAdd(mem.addr(h[0].refs), 1);
    out[0] = obj;
    i32(S_OK)
}

export c fn bicComAddRef(*u8 obj) : u32 unsafe {
    let h = mem.cast<ObjectHead>(obj);
    u32.wrap(core.atomicAdd(mem.addr(h[0].refs), 1) + 1)
}

export c fn bicComRelease(*u8 obj) : u32 unsafe {
    let h = mem.cast<ObjectHead>(obj);
    let left = core.atomicAdd(mem.addr(h[0].refs), -1) - 1;
    if left == 0 {
        let f = h[0].free;
        f(obj);
    }
    u32.wrap(left)
}

export c fn bicComDelegateInvoke(*u8 obj, *u8 a, *u8 b) : i32 unsafe {
    let f = mem.cast<ObjectHead>(obj)[0].call;
    f(obj, a, b)
}
