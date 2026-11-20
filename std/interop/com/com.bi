// com: calling COM objects (Windows' component model, and C++ objects of
// the same shape) through their vtables. A method is an `extern c fn`
// (or `extern com fn` when it returns a struct) whose first parameter is
// the object:
//
//     type GetBufferSize = extern c fn(*u8, *u32) : i32;
//     var u32 frames = 0;
//     let GetBufferSize f = com.method(client, 4);
//     let hr = f(client, mem.addr(frames));
//     if com.failed(hr) { return Error("GetBufferSize: {com.hex(hr)}"); }
//
// Every COM interface starts with IUnknown: QueryInterface (slot 0),
// AddRef (1) and Release (2). com_windows.bi adds the COM runtime
// (CoInitializeEx, CoCreateInstance, CoTaskMemFree) from ole32.

// Guid is a GUID (an IID or CLSID) as COM lays it out.
struct Guid {
    u32 a;
    u16 b;
    u16 c;
    [8]u8 d;
}

// guid builds {a-b-c-d0d1-d2d3d4d5d6d7}.
fn guid(u32 a, u16 b, u16 c, u8 d0, u8 d1, u8 d2, u8 d3, u8 d4, u8 d5, u8 d6, u8 d7) : Guid {
    Guid { a: a, b: b, c: c, d: [d0, d1, d2, d3, d4, d5, d6, d7] }
}

type QueryInterfaceFn = extern c fn(*u8, *Guid, **u8) : i32;
type RefFn = extern c fn(*u8) : u32;

// method returns slot i of a COM object's vtable as a function value.
fn method<T>(*u8 obj, int i) : T unsafe {
    let vtbl = mem.cast<*u8>(obj)[0];
    core.bitcast<T>(mem.cast<*u8>(vtbl)[i])
}

// release calls IUnknown::Release, if obj is not null.
fn release(*u8 obj) unsafe {
    if mem.isNull(obj) { return; }
    let RefFn f = method(obj, 2);
    f(obj);
}

// query calls IUnknown::QueryInterface: the object's iid interface, or a
// null pointer.
fn query(*u8 obj, Guid iid) : *u8 unsafe {
    var id = iid;
    var out = mem.null<u8>();
    let QueryInterfaceFn qi = method(obj, 0);
    if qi(obj, mem.addr(id), mem.addr(out)) < 0 { return mem.null<u8>(); }
    out
}

// failed reports whether an HRESULT is an error.
fn failed(i32 hr) : bool { hr < 0 }

// hex is an HRESULT as Windows prints it: 0x80070490.
fn hex(i32 hr) : str { "0x{u32.wrap(hr):hex}" }
