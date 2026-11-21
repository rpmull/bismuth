// Trust anchors on Windows: the current user's ROOT system store, which
// includes the machine's (crypt32). Windows fetches some roots only when
// its own chain building first needs them, so a root that was never used
// on the machine may be missing.

@link("crypt32") extern c fn CertOpenSystemStoreA(u64 prov, *u8 name) : *u8;
@link("crypt32") extern c fn CertEnumCertificatesInStore(*u8 store, *u8 prev) : *u8;
@link("crypt32") extern c fn CertCloseStore(*u8 store, u32 flags) : i32;

fn pathListSep() : str { ";" }

const X509_ASN_ENCODING = 1;

fn osRoots(ref Roots roots) : void ! X509Error unsafe {
    let store = CertOpenSystemStoreA(0, "ROOT".cstr());
    if mem.isNull(store) { return X509Error.Io("CertOpenSystemStore(ROOT) failed"); }
    var ctx = mem.null<u8>();
    loop {
        ctx = CertEnumCertificatesInStore(store, ctx);
        if mem.isNull(ctx) { break; }
        // CERT_CONTEXT: u32 dwCertEncodingType, BYTE* pbCertEncoded at 8,
        // u32 cbCertEncoded at 16
        let kind = mem.cast<u32>(ctx)[0];
        if (kind & X509_ASN_ENCODING) == 0 { continue; }
        let p = mem.cast<*u8>(mem.offset(ctx, 8))[0];
        let n = int(mem.cast<u32>(mem.offset(ctx, 16))[0]);
        match parse(Slice<u8>.fromRaw(p, n).toList()) {
            Ok(c) => ref roots.add(c),
            Err(e) => {},
        }
    }
    CertCloseStore(store, 0);
}
