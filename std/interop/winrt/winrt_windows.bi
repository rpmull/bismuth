// The Windows Runtime's own calls, from combase: initialization, HSTRINGs
// and activation; and the IInspectable, IClosable, IVectorView and event
// methods every program reaches for.

import std.os.windows;

@link("combase") extern c fn RoInitialize(i32 kind) : i32;
@link("combase") extern c fn RoUninitialize();
@link("combase") extern c fn RoGetActivationFactory(int cls, *com.Guid iid, **u8 out) : i32;
@link("combase") extern c fn RoActivateInstance(int cls, **u8 out) : i32;
@link("combase") extern c fn WindowsCreateString(*u16 s, u32 n, *int out) : i32;
@link("combase") extern c fn WindowsDeleteString(int h) : i32;
@link("combase") extern c fn WindowsDuplicateString(int h, *int out) : i32;
@link("combase") extern c fn WindowsGetStringRawBuffer(int h, *u32 n) : *u16;
@link("combase") extern c fn WindowsGetStringLen(int h) : u32;
@link("combase") extern c fn WindowsCompareStringOrdinal(int a, int b, *i32 result) : i32;

type InspectableIidsFn = extern c fn(*u8, *u32, **com.Guid) : i32;
type InspectableNameFn = extern c fn(*u8, *int) : i32;
type PlainFn = extern c fn(*u8) : i32;
type U32OutFn = extern c fn(*u8, *u32) : i32;
type GetManyFn = extern c fn(*u8, u32, u32, *u8, *u32) : i32;
type AddHandlerFn = extern c fn(*u8, *u8, *i64) : i32;
type RemoveHandlerFn = extern c fn(*u8, i64) : i32;

// init joins this thread to the Windows Runtime (RoInitialize): the
// multithreaded apartment by default, a single-threaded one with false.
// S_FALSE (already joined) succeeds too; either way an uninit is owed.
fn init(bool multithreaded = true) : void ! com.HrError unsafe {
    com.check(RoInitialize(multithreaded ? 1 : 0), "RoInitialize")?;
}

fn uninit() unsafe { RoUninitialize(); }

// ---------------------------------------------------------------- HSTRING

// HString owns an HSTRING, WinRT's immutable UTF-16 string: copies
// duplicate it (a reference count inside), the last one deletes it. The
// empty string is the null HSTRING. Pass one to a method as raw(); take
// one from an out parameter with attach (or takeHString for the text).
struct HString {
    priv int h;

    // new copies s into a new HSTRING.
    fn new(view str s) : HString unsafe {
        if s.isEmpty() { return HString { h: 0 }; }
        let w = windows.toUtf16(s);
        var int h = 0;
        if WindowsCreateString(w.asSlice().data(), u32.wrap(w.len()), mem.addr(h)) < 0 { panic("WindowsCreateString: out of memory"); }
        HString { h: h }
    }

    // attach takes over an HSTRING the caller owns (an out parameter's).
    fn attach(int h) : HString { HString { h: h } }

    // raw is the HSTRING, still owned by this value.
    fn raw(view self) : int { self.h }

    // detach hands the HSTRING to the caller; this value is left empty.
    fn detach(ref self) : int {
        let h = self.h;
        self.h = 0;
        h
    }

    // str is the text.
    fn str(view self) : str { hstringText(self.h) }

    // len is its length in UTF-16 code units.
    fn len(view self) : int unsafe { int(WindowsGetStringLen(self.h)) }

    fn isEmpty(view self) : bool { self.len() == 0 }

    // compare orders two strings by their UTF-16 code units: <0, 0 or >0.
    fn compare(view self, view HString o) : int unsafe {
        var i32 r = 0;
        WindowsCompareStringOrdinal(self.h, o.h, mem.addr(r));
        int(r)
    }

    fn clone(view self) : HString unsafe {
        var int out = 0;
        if self.h != 0 && WindowsDuplicateString(self.h, mem.addr(out)) < 0 { panic("WindowsDuplicateString: out of memory"); }
        HString { h: out }
    }

    fn drop(ref self) unsafe {
        if self.h != 0 { WindowsDeleteString(self.h); }
        self.h = 0;
    }

    fn format(view self, ref StrBuf b, str spec) { ref b.write(self.str()); }
}

// hstringText reads an HSTRING the caller does not own (0 is "").
fn hstringText(int h) : str unsafe {
    if h == 0 { return ""; }
    var u32 n = 0;
    let p = WindowsGetStringRawBuffer(h, mem.addr(n));
    windows.fromWide(p, int(n))
}

// takeHString reads an HSTRING the caller owns and deletes it.
fn takeHString(int h) : str unsafe {
    let s = hstringText(h);
    if h != 0 { WindowsDeleteString(h); }
    s
}

// ---------------------------------------------------------------- activation

// factory is a runtime class's activation factory (RoGetActivationFactory)
// as interface iid: IACTIVATIONFACTORY, or the class's statics or factory
// interface.
fn factory(view str className, com.Guid iid) : *u8 ! com.HrError unsafe {
    let name = HString.new(className);
    var i = iid;
    var out = mem.null<u8>();
    com.check(RoGetActivationFactory(name.raw(), mem.addr(i), mem.addr(out)), "RoGetActivationFactory {className}")?;
    out
}

// activate makes an instance of a class with a default constructor
// (RoActivateInstance), as IInspectable.
fn activate(view str className) : *u8 ! com.HrError unsafe {
    let name = HString.new(className);
    var out = mem.null<u8>();
    com.check(RoActivateInstance(name.raw(), mem.addr(out)), "RoActivateInstance {className}")?;
    out
}

// ---------------------------------------------------------------- IInspectable

// className is an object's runtime class name (GetRuntimeClassName).
fn className(*u8 obj) : str ! com.HrError unsafe {
    var int h = 0;
    let InspectableNameFn f = com.method(obj, 4);
    com.check(f(obj, mem.addr(h)), "GetRuntimeClassName")?;
    takeHString(h)
}

// iids lists the interfaces an object implements, besides IUnknown and
// IInspectable (GetIids).
fn iids(*u8 obj) : List<com.Guid> ! com.HrError unsafe {
    var u32 n = 0;
    var p = mem.null<com.Guid>();
    let InspectableIidsFn f = com.method(obj, 3);
    com.check(f(obj, mem.addr(n), mem.addr(p)), "GetIids")?;
    var List<com.Guid> out = [];
    for i in 0..int(n) { ref out.push(p[i]); }
    com.CoTaskMemFree(mem.cast<u8>(p));
    out
}

// close calls IClosable::Close (slot 6), as Rust's Drop of a closable
// WinRT object does; an object without IClosable is left as it is.
fn close(*u8 obj) : void ! com.HrError unsafe {
    if mem.isNull(obj) { return; }
    let c = com.query(obj, IID_ICLOSABLE);
    if mem.isNull(c) { return; }
    let PlainFn f = com.method(c, 6);
    let hr = f(c);
    com.release(c);
    com.check(hr, "IClosable.Close")?;
}

// ---------------------------------------------------------------- events

// An EventRegistrationToken: what an add_X method gives and remove_X takes.
type EventToken = i64;

// addHandler calls an event's add method (vtable slot `slot`) with a
// handler (a delegate: com.delegate makes them) and returns its token.
// The source keeps its own reference to the handler.
fn addHandler(*u8 obj, int slot, *u8 handler) : EventToken ! com.HrError unsafe {
    var i64 token = 0;
    let AddHandlerFn f = com.method(obj, slot);
    com.check(f(obj, handler, mem.addr(token)), "add handler (slot {slot})")?;
    token
}

// removeHandler calls the matching remove method (usually slot + 1).
fn removeHandler(*u8 obj, int slot, EventToken token) : void ! com.HrError unsafe {
    let RemoveHandlerFn f = com.method(obj, slot);
    com.check(f(obj, token), "remove handler (slot {slot})")?;
}

// ---------------------------------------------------------------- vectors

// vectorSize is an IVectorView's get_Size (slot 7).
fn vectorSize(*u8 vec) : int ! com.HrError unsafe {
    var u32 n = 0;
    let U32OutFn f = com.method(vec, 7);
    com.check(f(vec, mem.addr(n)), "IVectorView.Size")?;
    int(n)
}

// vectorItems reads every element of an IVectorView<T> with GetMany
// (slot 9), a batch at a time. T is the element's ABI type: a struct such
// as RectInt32, i32, an HSTRING or object pointer (`int`, `*u8`), which
// the caller then owns (vectorStrings reads HSTRINGs). An IVector's
// GetView (slot 8) gives its view.
fn vectorItems<T>(*u8 vec) : List<T> ! com.HrError unsafe {
    let n = vectorSize(vec)?;
    var List<T> out = List<T>.withCapacity(n);
    if n == 0 { return out; }
    let buf = mem.allocZeroed<T>(n);
    var u32 got = 0;
    let GetManyFn f = com.method(vec, 9);
    let hr = f(vec, 0, u32.wrap(n), mem.cast<u8>(buf), mem.addr(got));
    if hr < 0 {
        mem.free(buf);
        return com.HrError { call: "IVectorView.GetMany", hr: hr };
    }
    for i in 0..min(int(got), n) { ref out.push(mem.read(buf, i)); }
    mem.free(buf);
    out
}

// vectorStrings reads an IVectorView<String> (and frees the HSTRINGs).
fn vectorStrings(*u8 vec) : List<str> ! com.HrError unsafe {
    let hs = vectorItems<int>(vec)?;
    var List<str> out = [];
    for h in hs { ref out.push(takeHString(h)); }
    out
}
