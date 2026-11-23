// winrt: the Windows Runtime, reached as COM. A WinRT object is a COM
// object whose interfaces start with IInspectable (QueryInterface, AddRef,
// Release, then GetIids 3, GetRuntimeClassName 4, GetTrustLevel 5), so its
// own methods begin at slot 6 and are called with com.method; classes are
// activated by name through their factories, and strings are HSTRINGs.
//
//     winrt.init()?;
//     let f = winrt.factory("Windows.Foundation.Uri", iidUriFactory)?;
//     var u = mem.null<u8>();
//     let CreateUri create = com.method(f, 6);
//     com.check(create(f, winrt.HString.new("https://example.com/").raw(), mem.addr(u)), "CreateUri")?;
//
// This file is the part that works on every OS: the IIDs of the generic
// interfaces and the type signatures that parameterized ones are named by,
// with the IIDs WinRT derives from them (pinterfaceIid). winrt_windows.bi
// adds HSTRINGs, activation, IInspectable, IClosable, vectors and events.

import std.crypto;
import std.interop.com;

// Generic interfaces (windows.foundation.collections.h, windows.foundation.h):
// an instance's IID is pinterfaceIid(IID_X, [argument signatures]).
const IID_IITERABLE = com.Guid { a: 4205151722, b: 25108, c: 16919, d: [175, 218, 127, 70, 222, 88, 105, 179] };   // {FAA585EA-6214-4217-AFDA-7F46DE5869B3}
const IID_IITERATOR = com.Guid { a: 1786374243, b: 17152, c: 17818, d: [153, 102, 203, 182, 96, 150, 62, 225] };   // {6A79E863-4300-459A-9966-CBB660963EE1}
const IID_IVECTORVIEW = com.Guid { a: 3152149068, b: 45283, c: 17795, d: [186, 239, 31, 27, 46, 72, 62, 86] };   // {BBE1FA4C-B0E3-4583-BAEF-1F1B2E483E56}
const IID_IVECTOR = com.Guid { a: 2436052969, b: 4513, c: 17221, d: [163, 162, 78, 127, 149, 110, 34, 45] };   // {913337E9-11A1-4345-A3A2-4E7F956E222D}
const IID_IMAP = com.Guid { a: 1009329662, b: 34073, c: 17857, d: [170, 121, 25, 123, 103, 24, 193, 193] };   // {3C2925FE-8519-45C1-AA79-197B6718C1C1}
const IID_IMAPVIEW = com.Guid { a: 3833646656, b: 41784, c: 19162, d: [173, 207, 39, 34, 114, 228, 140, 185] };   // {E480CE40-A338-4ADA-ADCF-272272E48CB9}
const IID_IOBSERVABLEMAP = com.Guid { a: 1709124597, b: 48953, c: 16821, d: [174, 188, 90, 157, 134, 94, 71, 43] };   // {65DF2BF5-BF39-41B5-AEBC-5A9D865E472B}
const IID_IOBSERVABLEVECTOR = com.Guid { a: 1494739795, b: 20660, c: 18957, d: [179, 9, 101, 134, 43, 63, 29, 188] };   // {5917EB53-50B4-4A0D-B309-65862B3F1DBC}
const IID_MAPCHANGEDEVENTHANDLER = com.Guid { a: 395646963, b: 38126, c: 16888, d: [189, 220, 118, 138, 137, 85, 68, 243] };   // {179517F3-94EE-41F8-BDDC-768A895544F3}
const IID_VECTORCHANGEDEVENTHANDLER = com.Guid { a: 201660242, b: 40895, c: 19568, d: [170, 12, 14, 76, 130, 217, 167, 97] };   // {0C051752-9FBF-4C70-AA0C-0E4C82D9A761}
const IID_IMAPCHANGEDEVENTARGS = com.Guid { a: 2570712287, b: 1290, c: 19471, d: [170, 96, 119, 7, 95, 156, 71, 119] };   // {9939F4DF-050A-4C0F-AA60-77075F9C4777}
const IID_TYPEDEVENTHANDLER = com.Guid { a: 2648818996, b: 27361, c: 4576, d: [132, 225, 24, 169, 5, 188, 197, 63] };   // {9DE1C534-6AE1-11E0-84E1-18A905BCC53F}
const IID_EVENTHANDLER = com.Guid { a: 2648818997, b: 27361, c: 4576, d: [132, 225, 24, 169, 5, 188, 197, 63] };   // {9DE1C535-6AE1-11E0-84E1-18A905BCC53F}
const IID_IREFERENCE = com.Guid { a: 1640068870, b: 11621, c: 4576, d: [154, 232, 212, 133, 100, 1, 84, 114] };   // {61C17706-2D65-11E0-9AE8-D48564015472}
const IID_IASYNCOPERATION = com.Guid { a: 2680336571, b: 58438, c: 17634, d: [170, 97, 156, 171, 143, 99, 106, 242] };   // {9FC2B0BB-E446-44E2-AA61-9CAB8F636AF2}
const IID_ASYNCOPERATIONCOMPLETEDHANDLER = com.Guid { a: 4242337836, b: 58840, c: 17528, d: [145, 90, 77, 144, 183, 75, 131, 165] };   // {FCDCF02C-E5D8-4478-915A-4D90B74B83A5}

// Plain interfaces.
const IID_ICLOSABLE = com.Guid { a: 819308585, b: 32676, c: 16422, d: [131, 187, 215, 91, 174, 78, 169, 158] };   // {30D5A829-7FA4-4026-83BB-D75BAE4EA99E}
const IID_IASYNCINFO = com.Guid { a: 54, b: 0, c: 0, d: [192, 0, 0, 0, 0, 0, 0, 70] };   // {00000036-0000-0000-C000-000000000046}
const IID_IASYNCACTION = com.Guid { a: 1516535814, b: 33850, c: 19881, d: [134, 91, 157, 38, 229, 223, 173, 123] };   // {5A648006-843A-4DA9-865B-9D26E5DFAD7B}
const IID_ASYNCACTIONCOMPLETEDHANDLER = com.Guid { a: 2767019137, b: 30409, c: 16573, d: [139, 230, 177, 217, 15, 178, 10, 231] };   // {A4ED5C81-76C9-40BD-8BE6-B1D90FB20AE7}
const IID_IACTIVATIONFACTORY = com.Guid { a: 53, b: 0, c: 0, d: [192, 0, 0, 0, 0, 0, 0, 70] };   // {00000035-0000-0000-C000-000000000046}

// The namespace WinRT names parameterized interfaces under (a UUID v5).
const PINTERFACE_NAMESPACE = com.Guid { a: 301234901, b: 31603, c: 17088, d: [171, 174, 135, 139, 30, 22, 173, 238] };   // {11F47AD5-7B73-42C0-ABAE-878B1E16ADEE}

// Signatures of the fundamental types, as type arguments.
const SIG_BOOL = "b1";
const SIG_CHAR16 = "c2";
const SIG_I8 = "i1";
const SIG_U8 = "u1";
const SIG_I16 = "i2";
const SIG_U16 = "u2";
const SIG_I32 = "i4";
const SIG_U32 = "u4";
const SIG_I64 = "i8";
const SIG_U64 = "u8";
const SIG_F32 = "f4";
const SIG_F64 = "f8";
const SIG_GUID = "g16";
const SIG_STRING = "string";
const SIG_OBJECT = "cinterface(IInspectable)";

// interfaceSignature is a non-generic interface as a type argument: its
// IID, lowercase in braces.
fn interfaceSignature(com.Guid iid) : str { iid.lower() }

// classSignature is a runtime class as a type argument:
// rc(Windows.Foundation.Uri;{its default interface}).
fn classSignature(view str name, com.Guid defaultInterface) : str { "rc({name};{defaultInterface.lower()})" }

// delegateSignature is a non-generic delegate as a type argument.
fn delegateSignature(com.Guid iid) : str { "delegate({iid.lower()})" }

// enumSignature is an enum as a type argument: enum(name;i4), or u4 for a
// flags enum.
fn enumSignature(view str name, bool flags = false) : str { "enum({name};{flags ? "u4" : "i4"})" }

// structSignature is a struct as a type argument, its fields' signatures
// in order: struct(Windows.Graphics.RectInt32;i4;i4;i4;i4).
fn structSignature(view str name, view List<str> fields) : str {
    var b = StrBuf.new();
    ref b.write("struct(");
    ref b.write(name);
    for f in fields {
        ref b.writeByte(59);
        ref b.write(f);
    }
    ref b.writeByte(41);
    ref b.take()
}

// pinterfaceSignature is a parameterized interface or delegate instance's
// signature: pinterface({generic iid};arg;arg). It is also how one
// instance appears as another's argument.
fn pinterfaceSignature(com.Guid generic, view List<str> args) : str {
    var b = StrBuf.new();
    ref b.write("pinterface(");
    ref b.write(generic.lower());
    for a in args {
        ref b.writeByte(59);
        ref b.write(a);
    }
    ref b.writeByte(41);
    ref b.take()
}

// pinterfaceIid is the IID of a parameterized interface or delegate
// instance, as the WinRT type system derives it: IVectorView<String> is
// pinterfaceIid(IID_IVECTORVIEW, [SIG_STRING]),
// {2F13C006-A03A-5F69-B090-75A43E33423E}.
fn pinterfaceIid(com.Guid generic, view List<str> args) : com.Guid { iidFromSignature(pinterfaceSignature(generic, args)) }

// iidFromSignature is the UUID version 5 (SHA-1) of a type signature under
// PINTERFACE_NAMESPACE: the namespace's 16 bytes (big-endian), then the
// signature's UTF-8.
fn iidFromSignature(view str sig) : com.Guid {
    let ns = PINTERFACE_NAMESPACE;
    var List<u8> data = [];
    for i in 0..4 { ref data.push(u8((int(ns.a) >> ((3 - i) * 8)) & 255)); }
    for i in 0..2 { ref data.push(u8((int(ns.b) >> ((1 - i) * 8)) & 255)); }
    for i in 0..2 { ref data.push(u8((int(ns.c) >> ((1 - i) * 8)) & 255)); }
    for i in 0..8 { ref data.push(ns.d[i]); }
    ref data.append(sig.bytes());
    let h = crypto.sha1(data);
    let a = (int(h[0]) << 24) | (int(h[1]) << 16) | (int(h[2]) << 8) | int(h[3]);
    let b = (int(h[4]) << 8) | int(h[5]);
    // version 5 in the top bits of Data3, the RFC 4122 variant in Data4[0]
    let c = (((int(h[6]) << 8) | int(h[7])) & 4095) | 20480;
    var [8]u8 d;
    for i in 0..8 { d[i] = h[8 + i]; }
    d[0] = (d[0] & 63) | 128;
    com.Guid { a: u32(a), b: u16(b), c: u16(c), d: d }
}
