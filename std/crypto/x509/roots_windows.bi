// Trust anchors on Windows: the current user's ROOT system store, which
// includes the machine's (crypt32). Windows fetches some roots only when
// its own chain building first needs them, so a root that was never used
// on the machine may be missing: osVerify then asks Windows to build and
// check the chain (CertGetCertificateChain, which fetches the root, and
// CertVerifyCertificateChainPolicy with the SSL policy), as Go does.

@link("crypt32") extern c fn CertOpenSystemStoreA(u64 prov, *u8 name) : *u8;
@link("crypt32") extern c fn CertEnumCertificatesInStore(*u8 store, *u8 prev) : *u8;
@link("crypt32") extern c fn CertCloseStore(*u8 store, u32 flags) : i32;
@link("crypt32") extern c fn CertOpenStore(*u8 provider, u32 encoding, u64 prov, u32 flags, *u8 para) : *u8;
@link("crypt32") extern c fn CertAddEncodedCertificateToStore(*u8 store, u32 encoding, *u8 data, u32 n, u32 disposition, **u8 added) : i32;
@link("crypt32") extern c fn CertFreeCertificateContext(*u8 ctx) : i32;
@link("crypt32") extern c fn CertGetCertificateChain(*u8 engine, *u8 cert, *u8 time, *u8 store, *u8 para, u32 flags, *u8 reserved, **u8 chain) : i32;
@link("crypt32") extern c fn CertVerifyCertificateChainPolicy(*u8 policy, *u8 chain, *u8 para, *u8 status) : i32;
@link("crypt32") extern c fn CertFreeCertificateChain(*u8 chain);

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

const PKCS_7_ASN_ENCODING = 65536;
const CERT_STORE_PROV_MEMORY = 2;
const CERT_STORE_ADD_ALWAYS = 4;
const CERT_CHAIN_POLICY_SSL = 4;
const AUTHTYPE_CLIENT = 1;
const AUTHTYPE_SERVER = 2;
const SECURITY_FLAG_IGNORE_CERT_CN_INVALID = 4096;

// osVerify asks Windows whether chain (the leaf first, then the
// certificates the peer sent) leads to a root it trusts, fetching a root
// it has not stored yet, and passes its SSL policy for name (not checked
// for an IP address, which verify has checked). It may wait on the
// network.
fn osVerify(view List<Certificate> chain, view str name, Purpose purpose) : bool unsafe {
    if chain.len() == 0 { return false; }
    let encoding = u32.wrap(X509_ASN_ENCODING | PKCS_7_ASN_ENCODING);
    let store = CertOpenStore(core.bitcast<*u8>(CERT_STORE_PROV_MEMORY), 0, 0, 0, mem.null<u8>());
    if mem.isNull(store) { return false; }
    defer CertCloseStore(store, 0);
    var leaf = mem.null<u8>();
    for i, c in chain {
        let d = c.raw.asSlice().data();
        let added = i == 0 ? mem.addr(leaf) : mem.null<*u8>();
        if CertAddEncodedCertificateToStore(store, encoding, d, u32.wrap(c.raw.len()), CERT_STORE_ADD_ALWAYS, added) == 0 && i == 0 { return false; }
    }
    if mem.isNull(leaf) { return false; }
    defer CertFreeCertificateContext(leaf);

    // CERT_CHAIN_PARA: cbSize at 0, RequestedUsage at 8 (dwType at 8,
    // cUsageIdentifier at 16, rgpszUsageIdentifier at 24)
    let oid = purpose == .ClientAuth ? "1.3.6.1.5.5.7.3.2" : "1.3.6.1.5.5.7.3.1";
    var [1]int oids;
    oids[0] = core.bitcast<int>(oid.cstr());
    var [4]int para;
    let pp = mem.cast<u8>(mem.addr(para));
    mem.cast<u32>(pp)[0] = 32;
    if purpose != .Any {
        mem.cast<u32>(mem.offset(pp, 16))[0] = 1;   // dwType USAGE_MATCH_TYPE_AND (0), one usage
        para[3] = core.bitcast<int>(mem.addr(oids));
    }
    var chainCtx = mem.null<u8>();
    if CertGetCertificateChain(mem.null<u8>(), leaf, mem.null<u8>(), store, pp, 0, mem.null<u8>(), mem.addr(chainCtx)) == 0 { return false; }
    defer CertFreeCertificateChain(chainCtx);

    // SSL_EXTRA_CERT_CHAIN_POLICY_PARA: cbSize at 0, dwAuthType 4,
    // fdwChecks 8, pwszServerName 16
    let isIp = parseIp(name) != null;
    let wname = wide(isIp ? "" : name);
    defer mem.free(wname);
    var [3]int extra;
    let ep = mem.cast<u8>(mem.addr(extra));
    mem.cast<u32>(ep)[0] = 24;
    mem.cast<u32>(mem.offset(ep, 4))[0] = u32.wrap(purpose == .ClientAuth ? AUTHTYPE_CLIENT : AUTHTYPE_SERVER);
    if name == "" || isIp {
        mem.cast<u32>(mem.offset(ep, 8))[0] = u32.wrap(SECURITY_FLAG_IGNORE_CERT_CN_INVALID);
    } else {
        extra[2] = core.bitcast<int>(wname);
    }
    // CERT_CHAIN_POLICY_PARA: cbSize, dwFlags, pvExtraPolicyPara at 8
    var [2]int policy;
    let pol = mem.cast<u8>(mem.addr(policy));
    mem.cast<u32>(pol)[0] = 16;
    policy[1] = core.bitcast<int>(ep);
    // CERT_CHAIN_POLICY_STATUS: cbSize, dwError at 4, ...
    var [3]int status;
    let st = mem.cast<u8>(mem.addr(status));
    mem.cast<u32>(st)[0] = 24;
    if CertVerifyCertificateChainPolicy(core.bitcast<*u8>(CERT_CHAIN_POLICY_SSL), chainCtx, pol, st) == 0 { return false; }
    mem.cast<u32>(mem.offset(st, 4))[0] == 0
}

// wide is s as UTF-16 with a NUL after it (host names are ASCII, or
// punycode), in a buffer the caller frees.
fn wide(view str s) : *u16 unsafe {
    let w = mem.alloc<u16>(s.len() + 1);
    for i in 0..s.len() { w[i] = u16(s.byteAt(i)); }
    w[s.len()] = 0;
    w
}
