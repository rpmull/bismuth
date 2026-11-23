// std.interop.com and std.interop.winrt on Windows: GUIDs as text both
// ways, WinRT's parameterized-interface IIDs, HRESULT text, BSTRs and
// VARIANTs, a COM object made in Bismuth and called through its vtable,
// HSTRINGs, activation by class name (a default constructor, a factory),
// and a Bismuth delegate the OS calls back: a PropertySet's MapChanged
// event handler. The HRESULT messages are the English ones.

import std.interop.com;
import std.interop.winrt;

fn check(str what, bool ok) { print("{what}: {ok ? "ok" : "FAILED"}"); }

// ---- an interface made up for the test, implemented in Bismuth:
// Add(a, b, *sum) at slot 3, Calls() at slot 4

type AddFn = extern c fn(*u8, i32, i32, *i32) : i32;
type CallsFn = extern c fn(*u8) : u32;

fn iidCalc() : com.Guid { com.parseGuid("7a9b0c1d-2e3f-4a5b-8c6d-7e8f9a0b1c2d").expect("iidCalc") }

struct Calc {
    Atomic<int> calls;
}

export c fn testCalcAdd(*u8 this, i32 a, i32 b, *i32 sum) : i32 {
    unsafe {
        com.state<Calc>(this)[0].calls.add(1);
        sum[0] = a + b;
    }
    i32(com.S_OK)
}

export c fn testCalcCalls(*u8 this) : u32 { unsafe { u32.wrap(com.state<Calc>(this)[0].calls.load()) } }

// ---- WinRT ABI shapes

type CreateUriFn = extern c fn(*u8, int, **u8) : i32;
type HStringOutFn = extern c fn(*u8, *int) : i32;
type I32OutFn = extern c fn(*u8, *i32) : i32;
type U32OutFn = extern c fn(*u8, *u32) : i32;
type CreateInt32Fn = extern c fn(*u8, i32, **u8) : i32;
type InsertFn = extern c fn(*u8, int, *u8, *u8) : i32;
type LookupFn = extern c fn(*u8, int, **u8) : i32;
type HasKeyFn = extern c fn(*u8, int, *u8) : i32;
type RemoveFn = extern c fn(*u8, int) : i32;

// MapChangedEventHandler<String, Object>::Invoke(sender, IMapChangedEventArgs<String>):
// what changed (get_CollectionChange, slot 6) and the key (get_Key, slot 7)
fn onMapChanged(Mutex<List<str>> seen, *u8 sender, *u8 args) : i32 {
    unsafe {
        var i32 change = -1;
        let I32OutFn getChange = com.method(args, 6);
        getChange(args, mem.addr(change));
        var int key = 0;
        let HStringOutFn getKey = com.method(args, 7);
        getKey(args, mem.addr(key));
        let k = winrt.takeHString(key);
        seen.lock(l => { ref l.push("{change}:{k}"); });
    }
    i32(com.S_OK)
}

fn uriText(*u8 uri, int slot) : str {
    unsafe {
        var int h = 0;
        let HStringOutFn f = com.method(uri, slot);
        if f(uri, mem.addr(h)) < 0 { return "?"; }
        winrt.takeHString(h)
    }
}

fn int32Value(*u8 pvs, int v) : *u8 {
    unsafe {
        var out = mem.null<u8>();
        // IPropertyValueStatics::CreateInt32
        let CreateInt32Fn f = com.method(pvs, 10);
        com.check(f(pvs, i32.wrap(v), mem.addr(out)), "CreateInt32").expect("CreateInt32");
        out
    }
}

fn insert(*u8 map, str key, *u8 value) : bool {
    unsafe {
        let k = winrt.HString.new(key);
        var u8 replaced = 0;
        let InsertFn f = com.method(map, 10);
        com.check(f(map, k.raw(), value, mem.addr(replaced)), "Insert").expect("Insert");
        replaced != 0
    }
}

fn guids() {
    let g = com.parseGuid("\{6b29fc40-ca47-1067-b31d-00dd010662da\}").expect("parseGuid");
    print("guid {g}");
    print("lower {g.lower()} {g:x}");
    check("parse bare", com.parseGuid("6B29FC40-CA47-1067-B31D-00DD010662DA").expect("bare") == g);
    print("bytes {g.bytes():hex}");
    check("bytes round trip", com.guidFromBytes(g.bytes()).expect("fromBytes") == g);
    check("bad guids", com.parseGuid("\{6b29fc40-ca47-1067-b31d-00dd010662d\}").isErr() && com.parseGuid("6b29fc40xca47-1067-b31d-00dd010662da").isErr() && com.parseGuid("6b29fc40-ca47-1067-b31d-00dd010662dg").isErr());
    print("IUnknown {com.IID_IUNKNOWN}");
    print("IAgileObject {com.IID_IAGILEOBJECT}");
    print("IInspectable {com.IID_IINSPECTABLE}");
    check("null guid", com.GUID_NULL.isNull() && !g.isNull());
    let a = com.newGuid();
    let b = com.newGuid();
    check("newGuid", !(a == b) && (int(a.c) >> 12) == 4);
    // parameterized interfaces, as WinRT derives their IIDs
    print("IVectorView<String> {winrt.pinterfaceIid(winrt.IID_IVECTORVIEW, [winrt.SIG_STRING])}");
    print("IMap<String, Object> {winrt.pinterfaceIid(winrt.IID_IMAP, [winrt.SIG_STRING, winrt.SIG_OBJECT])}");
    let pool = winrt.classSignature("Windows.Graphics.Capture.Direct3D11CaptureFramePool", com.parseGuid("24eb6d22-1975-422e-82e7-780dbd8ddf24").expect("pool"));
    print("TypedEventHandler<FramePool, Object> {winrt.pinterfaceIid(winrt.IID_TYPEDEVENTHANDLER, [pool, winrt.SIG_OBJECT])}");
    let rect = winrt.structSignature("Windows.Graphics.RectInt32", [winrt.SIG_I32, winrt.SIG_I32, winrt.SIG_I32, winrt.SIG_I32]);
    print("IVectorView<RectInt32> {winrt.pinterfaceIid(winrt.IID_IVECTORVIEW, [rect])}");
    print("IAsyncOperation<Boolean> {winrt.pinterfaceIid(winrt.IID_IASYNCOPERATION, [winrt.SIG_BOOL])}");
    print("signature {winrt.pinterfaceSignature(winrt.IID_IMAP, [winrt.SIG_STRING, winrt.SIG_OBJECT])}");
}

fn hresults() {
    print("hex {com.hex(i32(com.E_NOINTERFACE))}");
    print("names {com.hrName(i32(com.E_NOINTERFACE))} {com.hrName(i32(com.S_OK))} [{com.hrName(i32(12345))}]");
    print("fromWin32 {com.hex(com.fromWin32(5))} {com.fromWin32(0)}");
    print("text {com.hrText(i32(com.E_ACCESSDENIED))}");
    print("text {com.hrText(i32(com.E_NOINTERFACE))}");
    print("text {com.hrText(i32(com.E_INVALIDARG))}");
    print("no text {com.hrText(i32.wrap(2684359220))}");
    match com.check(i32(com.E_FAIL), "Frob") {
        Ok(_) => print("check E_FAIL: FAILED"),
        Err(e) => print("error {e}"),
    }
    check("check S_FALSE", com.check(i32(com.S_FALSE), "Frob").isOk());
}

fn variants() {
    unsafe {
        let b = com.bstr("héllo 😀");
        print("bstr {com.fromBstr(b)}");
        com.freeBstr(b);
    }
    let v = com.Variant.ofI4(i32(42));
    print("i4 {v.kind()} {v.asInt() ?? -1} {v.text().or("?")} {v.asStr() ?? "none"}");
    var s = com.Variant.ofStr("123");
    print("bstr variant {s.kind()} {s.asStr() ?? "?"}");
    var n = s.convert(com.VT_I4).expect("convert");
    print("bstr to i4 {n.kind()} {n.asInt() ?? -1}");
    var c = s.copy().expect("copy");
    unsafe { ref s.clear(); }
    print("copy {c.asStr() ?? "?"}, cleared {s.isEmpty()}");
    unsafe { ref c.clear(); }
    let t = com.Variant.ofBool(true);
    print("bool {t.asBool() ?? false} {t.text().or("?")}");
    print("i8 {com.Variant.ofI8(i64(-5)).asInt() ?? 0} u4 {com.Variant.ofU4(u32(7)).asInt() ?? 0} r8 {com.Variant.ofF64(f64(1.5)).asF64() ?? 0.0}");
    print("size {sizeof(com.Variant)}");
}

// the Bismuth object, called through its vtable as C or C++ would
fn bismuthObject() {
    unsafe {
        let obj = com.implement([iidCalc()], [core.fnAddr(testCalcAdd), core.fnAddr(testCalcCalls)], Calc { calls: Atomic<int>(0) });
        print("refs {com.refs(obj)}");
        let calc = com.cast(obj, iidCalc()).expect("QueryInterface ICalc");
        print("after QueryInterface {com.refs(obj)}, same pointer {core.bitcast<int>(calc) == core.bitcast<int>(obj)}");
        var i32 sum = 0;
        let AddFn add = com.method(calc, 3);
        let hr = add(calc, 40, 2, mem.addr(sum));
        add(calc, 1, 2, mem.addr(sum));
        let CallsFn calls = com.method(calc, 4);
        print("add {com.hrName(hr)} {sum}, calls {calls(calc)}");
        let unk = com.query(obj, com.IID_IUNKNOWN);
        let agile = com.query(obj, com.IID_IAGILEOBJECT);
        print("IUnknown {!mem.isNull(unk)}, IAgileObject {!mem.isNull(agile)}, refs {com.refs(obj)}");
        com.release(unk);
        com.release(agile);
        var out = mem.null<u8>();
        let no = com.queryHr(obj, com.IID_IMARSHAL, ref out);
        print("IMarshal {com.hrName(no)} {mem.isNull(out)}");
        match com.cast(obj, com.IID_IMARSHAL) {
            Ok(_) => print("cast IMarshal: FAILED"),
            Err(e) => print("cast error {com.hrName(e.hr)}"),
        }
        print("AddRef {com.addRef(obj)}, Release {com.releaseCount(obj)}");
        ptrs(obj);
        print("after Ptrs {com.refs(obj)}");
        var held = com.Variant.ofUnknown(obj);
        print("in a VARIANT {com.refs(obj)} {held.kind()} {core.bitcast<int>(held.asUnknown()) == core.bitcast<int>(obj)}");
        ref held.clear();
        print("cleared {com.refs(obj)}");
        print("Release {com.releaseCount(calc)}");
        print("last Release {com.releaseCount(obj)}");
    }
}

fn ptrs(*u8 obj) {
    unsafe {
        let p = com.Ptr.borrow(obj);
        let q = p;
        print("Ptr copies {com.refs(obj)}");
        let c = p.cast(iidCalc()).expect("Ptr.cast");
        let CallsFn calls = c.method(4);
        print("Ptr cast {com.refs(obj)}, calls {calls(c.raw())}");
        let none = p.query(com.IID_IMARSHAL);
        print("Ptr query {none.isNull()} {q.isNull()}");
    }
}

fn hstrings() {
    let hs = winrt.HString.new("héllo 😀 wörld");
    print("hstring {hs} {hs.len()}");
    let dup = hs.clone();
    print("copy {dup.str() == hs.str()} {dup.compare(hs)}");
    let empty = winrt.HString.new("");
    print("empty [{empty}] {empty.raw()} {empty.len()} {empty.isEmpty()}");
    print("order {winrt.HString.new("a").compare(winrt.HString.new("b")) < 0}");
    var d = winrt.HString.new("detached");
    let raw = ref d.detach();
    unsafe { print("detach {winrt.takeHString(raw)} {d.isEmpty()}"); }
}

fn activation() {
    unsafe {
        // a factory: Uri's IUriRuntimeClassFactory::CreateUri (slot 6), and
        // HSTRINGs back from it
        let fac = winrt.factory("Windows.Foundation.Uri", com.parseGuid("44a9796f-723e-4fdf-a218-033e75b0c084").expect("iid")).expect("Uri factory");
        let text = winrt.HString.new("https://example.com:8080/a/b?x=1#frag");
        var uri = mem.null<u8>();
        let CreateUriFn create = com.method(fac, 6);
        com.check(create(fac, text.raw(), mem.addr(uri)), "CreateUri").expect("CreateUri");
        com.release(fac);
        print("uri class {winrt.className(uri).or("?")}");
        // IUriRuntimeClass: AbsoluteUri 6, Host 11, Path 13, SchemeName 17, Port 19
        print("uri {uriText(uri, 6)} host {uriText(uri, 11)} path {uriText(uri, 13)} scheme {uriText(uri, 17)}");
        var i32 port = 0;
        let I32OutFn getPort = com.method(uri, 19);
        getPort(uri, mem.addr(port));
        print("port {port}");
        check("uri iids", winrt.iids(uri).or([]).len() > 0);
        check("close without IClosable", winrt.close(uri).isOk());
        com.release(uri);
        match winrt.activate("Windows.Foundation.NoSuchClass") {
            Ok(_) => print("missing class: FAILED"),
            Err(e) => print("missing class {com.hrName(e.hr)}"),
        }

        // a default constructor, and an event: a Bismuth delegate the
        // PropertySet calls as its map changes
        let ps = winrt.activate("Windows.Foundation.Collections.PropertySet").expect("PropertySet");
        print("class {winrt.className(ps).or("?")}");
        let List<str> args = [winrt.SIG_STRING, winrt.SIG_OBJECT];
        let map = com.cast(ps, winrt.pinterfaceIid(winrt.IID_IMAP, args)).expect("IMap<String, Object>");
        let obs = com.cast(ps, winrt.pinterfaceIid(winrt.IID_IOBSERVABLEMAP, args)).expect("IObservableMap<String, Object>");
        let seen = Mutex<List<str>>(List<str>());
        let handler = com.delegate(winrt.pinterfaceIid(winrt.IID_MAPCHANGEDEVENTHANDLER, args), seen, onMapChanged);
        // IObservableMap: add_MapChanged 6, remove_MapChanged 7
        let token = winrt.addHandler(obs, 6, handler).expect("add_MapChanged");
        check("handler held", com.refs(handler) >= 2);
        let pvs = winrt.factory("Windows.Foundation.PropertyValue", com.parseGuid("629bdbc8-d932-4ff4-96b9-8d96c5c1e858").expect("iid")).expect("PropertyValue statics");
        let v42 = int32Value(pvs, 42);
        let v43 = int32Value(pvs, 43);
        com.release(pvs);
        // IMap: Lookup 6, Size 7, HasKey 8, Insert 10, Remove 11
        print("insert answer, replaced {insert(map, "answer", v42)}");
        print("insert question, replaced {insert(map, "question", v42)}");
        let k = winrt.HString.new("answer");
        let RemoveFn remove = com.method(map, 11);
        com.check(remove(map, k.raw()), "Remove").expect("Remove");
        winrt.removeHandler(obs, 7, token).expect("remove_MapChanged");
        check("handler released", com.refs(handler) == 1);
        print("insert answer, replaced {insert(map, "answer", v43)}");
        print("insert question, replaced {insert(map, "question", v43)}");
        print("events {seen.get()}");
        var u32 size = 0;
        let U32OutFn getSize = com.method(map, 7);
        getSize(map, mem.addr(size));
        var u8 has = 0;
        let HasKeyFn hasKey = com.method(map, 8);
        hasKey(map, k.raw(), mem.addr(has));
        var found = mem.null<u8>();
        let LookupFn lookup = com.method(map, 6);
        com.check(lookup(map, k.raw(), mem.addr(found)), "Lookup").expect("Lookup");
        // the boxed value, through IReference<Int32>
        let boxed = com.cast(found, winrt.pinterfaceIid(winrt.IID_IREFERENCE, [winrt.SIG_I32])).expect("IReference<Int32>");
        var i32 value = 0;
        let I32OutFn getValue = com.method(boxed, 6);
        getValue(boxed, mem.addr(value));
        print("size {size}, has answer {has != 0}, answer {value}");
        com.release(boxed);
        com.release(found);
        com.release(v42);
        com.release(v43);
        com.release(obs);
        com.release(map);
        com.release(ps);
        print("handler's last Release {com.releaseCount(handler)}");
    }
}

fn main() {
    guids();
    hresults();
    unsafe { com.init().expect("CoInitializeEx"); }
    variants();
    bismuthObject();
    hstrings();
    unsafe { winrt.init().expect("RoInitialize"); }
    activation();
    print("done");
}
