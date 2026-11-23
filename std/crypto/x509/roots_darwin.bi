// Trust anchors on macOS: Security.framework, loaded at run time: the
// system's anchors (SecTrustCopyAnchorCertificates) and the certificates
// an administrator or the user marked as trusted roots without
// conditions (SecTrustSettingsCopyCertificates with empty trust
// settings). Certificates with restricted trust settings are left out.

import std.interop.dl;

type SecCopyAnchors = extern c fn(**u8) : i32;
type SecCopyCerts = extern c fn(i32, **u8) : i32;
type SecCopySettings = extern c fn(*u8, i32, **u8) : i32;
type SecCopyData = extern c fn(*u8) : *u8;
type CfCount = extern c fn(*u8) : int;
type CfAt = extern c fn(*u8, int) : *u8;
type CfBytes = extern c fn(*u8) : *u8;
type CfRelease = extern c fn(*u8);

fn pathListSep() : str { ":" }

struct SecApi {
    SecCopyAnchors anchors;
    SecCopyCerts certs;
    SecCopySettings settings;
    SecCopyData data;
    CfCount count;
    CfAt at;
    CfCount dataLen;
    CfBytes dataPtr;
    CfRelease release;
}

fn osRoots(ref Roots roots) : void ! X509Error unsafe {
    let sec = dl.open("/System/Library/Frameworks/Security.framework/Security");
    let cf = dl.open("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation");
    if sec == null || cf == null { return X509Error.Io("cannot load Security.framework"); }
    let api = SecApi {
        anchors: core.bitcast<SecCopyAnchors>(sec.sym("SecTrustCopyAnchorCertificates")),
        certs: core.bitcast<SecCopyCerts>(sec.sym("SecTrustSettingsCopyCertificates")),
        settings: core.bitcast<SecCopySettings>(sec.sym("SecTrustSettingsCopyTrustSettings")),
        data: core.bitcast<SecCopyData>(sec.sym("SecCertificateCopyData")),
        count: core.bitcast<CfCount>(cf.sym("CFArrayGetCount")),
        at: core.bitcast<CfAt>(cf.sym("CFArrayGetValueAtIndex")),
        dataLen: core.bitcast<CfCount>(cf.sym("CFDataGetLength")),
        dataPtr: core.bitcast<CfBytes>(cf.sym("CFDataGetBytePtr")),
        release: core.bitcast<CfRelease>(cf.sym("CFRelease")),
    };
    var arr = mem.null<u8>();
    if api.anchors(mem.addr(arr)) == 0 && !mem.isNull(arr) {
        addArray(ref roots, api, arr, -1);
        api.release(arr);
    }
    // the admin (1) and user (0) trust settings domains
    for domain in [1, 0] {
        var a = mem.null<u8>();
        if api.certs(i32(domain), mem.addr(a)) == 0 && !mem.isNull(a) {
            addArray(ref roots, api, a, domain);
            api.release(a);
        }
    }
}

// addArray adds the certificates of a CFArray of SecCertificateRefs; for
// a trust settings domain (0 or 1), only those trusted as roots without
// conditions.
fn addArray(ref Roots roots, view SecApi api, *u8 arr, int domain) unsafe {
    let n = api.count(arr);
    for i in 0..n {
        let cert = api.at(arr, i);
        if domain >= 0 {
            var settings = mem.null<u8>();
            if api.settings(cert, i32(domain), mem.addr(settings)) != 0 || mem.isNull(settings) { continue; }
            let unconditional = api.count(settings) == 0;
            api.release(settings);
            if !unconditional { continue; }
        }
        let data = api.data(cert);
        if mem.isNull(data) { continue; }
        let len = api.dataLen(data);
        let p = api.dataPtr(data);
        match parse(Slice<u8>.fromRaw(p, len).toList()) {
            Ok(c) => ref roots.add(c),
            Err(e) => {},
        }
        api.release(data);
    }
}

// osVerify: no verifier of the system's beyond its anchors here.
fn osVerify(view List<Certificate> chain, view str name, Purpose purpose) : bool { false }
