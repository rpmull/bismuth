// objc: the Objective-C runtime (macOS), loaded at run time, for talking
// to Cocoa, Metal and the other Apple frameworks from Bismuth.
//
// A message send is a call of objc_msgSend cast to the method's C type,
// receiver and selector first:
//
//     let app = objc.msg0(objc.cls("NSApplication"), objc.sel("sharedApplication"));
//     let f = objc.send<extern c fn(*u8, *u8, u64) : i8>();
//     f(app, objc.sel("setActivationPolicy:"), 0);
//
// On x86-64, methods returning a struct larger than 16 bytes (NSRect) go
// through objc_msgSend_stret: sendStret<T>() gives it, and Bismuth's C ABI
// passes the hidden result pointer first, as that entry point expects.
// arm64 has no objc_msgSend_stret: there sendStret<T>() is objc_msgSend,
// which returns NSRect and the other float structs in d0-d3 and others
// through x8, as the C ABI does.
// Every function here is unsafe in effect: nothing checks that a method
// has the type it is called with.

import std.interop.dl;

struct Runtime {
    *u8 msgSend;
    *u8 msgSendStret;
    extern c fn(*u8) : *u8 getClass;
    extern c fn(*u8) : *u8 registerName;
    extern c fn(*u8, *u8, int) : *u8 allocateClassPair;
    extern c fn(*u8) registerClassPair;
    extern c fn(*u8, *u8, *u8, *u8) : i8 addMethod;
    extern c fn(*u8, *u8, *u8, int) setAssociatedObject;
    extern c fn(*u8, *u8) : *u8 getAssociatedObject;
    extern c fn() : *u8 poolPush;
    extern c fn(*u8) poolPop;
    bool ok;
}

fn rtCell() : *Runtime unsafe { mem.cast<Runtime>(core.static<Runtime>("objc.runtime")) }

// load opens libobjc (once); false when there is no Objective-C runtime.
fn load() : bool unsafe {
    let r = rtCell();
    if r[0].ok { return true; }
    let lm = dl.open("/usr/lib/libobjc.A.dylib");
    if lm == null { return false; }
    let l = lm;
    r[0].msgSend = l.sym("objc_msgSend");
    r[0].msgSendStret = l.sym("objc_msgSend_stret");
    // arm64 has no objc_msgSend_stret (issue 709)
    if mem.isNull(r[0].msgSendStret) { r[0].msgSendStret = r[0].msgSend; }
    r[0].getClass = core.bitcast<extern c fn(*u8) : *u8>(l.sym("objc_getClass"));
    r[0].registerName = core.bitcast<extern c fn(*u8) : *u8>(l.sym("sel_registerName"));
    r[0].allocateClassPair = core.bitcast<extern c fn(*u8, *u8, int) : *u8>(l.sym("objc_allocateClassPair"));
    r[0].registerClassPair = core.bitcast<extern c fn(*u8)>(l.sym("objc_registerClassPair"));
    r[0].addMethod = core.bitcast<extern c fn(*u8, *u8, *u8, *u8) : i8>(l.sym("class_addMethod"));
    r[0].setAssociatedObject = core.bitcast<extern c fn(*u8, *u8, *u8, int)>(l.sym("objc_setAssociatedObject"));
    r[0].getAssociatedObject = core.bitcast<extern c fn(*u8, *u8) : *u8>(l.sym("objc_getAssociatedObject"));
    r[0].poolPush = core.bitcast<extern c fn() : *u8>(l.sym("objc_autoreleasePoolPush"));
    r[0].poolPop = core.bitcast<extern c fn(*u8)>(l.sym("objc_autoreleasePoolPop"));
    r[0].ok = !mem.isNull(r[0].msgSend) && !mem.isNull(core.bitcast<*u8>(r[0].getClass));
    r[0].ok
}

// framework loads /System/Library/Frameworks/<name>.framework/<name>, which
// registers its classes; null when it is missing.
fn framework(str name) : dl.Lib? { dl.open("/System/Library/Frameworks/{name}.framework/{name}") }

fn cls(str name) : *u8 unsafe { rtCell()[0].getClass(name.cstr()) }
fn sel(str name) : *u8 unsafe { rtCell()[0].registerName(name.cstr()) }

// send is objc_msgSend as a function of type T.
fn send<T>() : T unsafe { core.bitcast<T>(rtCell()[0].msgSend) }
// sendStret is objc_msgSend_stret (x86-64), for struct results over 16
// bytes; on arm64, which has none, objc_msgSend.
fn sendStret<T>() : T unsafe { core.bitcast<T>(rtCell()[0].msgSendStret) }

// The common shapes: no argument, one object, one integer.
fn msg0(*u8 obj, *u8 s) : *u8 unsafe { send<extern c fn(*u8, *u8) : *u8>()(obj, s) }
fn msg1(*u8 obj, *u8 s, *u8 a) : *u8 unsafe { send<extern c fn(*u8, *u8, *u8) : *u8>()(obj, s, a) }
fn msgU(*u8 obj, *u8 s, u64 a) : *u8 unsafe { send<extern c fn(*u8, *u8, u64) : *u8>()(obj, s, a) }
fn msgB(*u8 obj, *u8 s, bool a) unsafe { send<extern c fn(*u8, *u8, i8)>()(obj, s, a ? 1 : 0); }
fn msgRetU(*u8 obj, *u8 s) : u64 unsafe { send<extern c fn(*u8, *u8) : u64>()(obj, s) }
fn msgRetF(*u8 obj, *u8 s) : f64 unsafe { send<extern c fn(*u8, *u8) : f64>()(obj, s) }

// call sends a selector by name with no arguments.
fn call(*u8 obj, str s) : *u8 { msg0(obj, sel(s)) }

// nsString makes an autoreleased NSString from a str.
fn nsString(str s) : *u8 unsafe { msg1(cls("NSString"), sel("stringWithUTF8String:"), s.cstr()) }

// toStr reads an NSString.
fn toStr(*u8 ns) : str unsafe {
    if mem.isNull(ns) { return ""; }
    let p = msg0(ns, sel("UTF8String"));
    if mem.isNull(p) { return ""; }
    core.strFromBytes(p, core.strlen(p))
}

// subclass makes and registers a class deriving from base, with methods
// given as (selector, C function address, type encoding).
fn subclass(str name, str base, List<(str, *u8, str)> methods) : *u8 unsafe {
    let r = rtCell();
    let existing = cls(name);
    if !mem.isNull(existing) { return existing; }
    let c = r[0].allocateClassPair(cls(base), name.cstr(), 0);
    for m in methods {
        let (s, imp, types) = m;
        r[0].addMethod(c, sel(s), imp, types.cstr());
    }
    r[0].registerClassPair(c);
    c
}

// setTag and tag attach a raw pointer to an object (an associated object
// with the assign policy, keyed by key's address).
fn setTag(*u8 obj, *u8 key, *u8 value) unsafe { rtCell()[0].setAssociatedObject(obj, key, value, 0); }
fn tag(*u8 obj, *u8 key) : *u8 unsafe { rtCell()[0].getAssociatedObject(obj, key) }

fn poolPush() : *u8 unsafe { rtCell()[0].poolPush() }
fn poolPop(*u8 p) unsafe { rtCell()[0].poolPop(p); }
