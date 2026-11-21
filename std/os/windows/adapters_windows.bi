// Network adapters (iphlpapi): GetAdaptersAddresses, with each adapter's
// names, MAC address, MTU, state, unicast addresses and gateways.

@link("iphlpapi") extern c fn GetAdaptersAddresses(u32 family, u32 flags, *u8 reserved, *u8 buf, *u32 size) : u32;

const AF_INET_WIN = 2;
const AF_INET6_WIN = 23;
const ERROR_NO_DATA = 232;

// Interface types (ipifcons.h) worth naming, for Adapter.kind.
const IF_TYPE_ETHERNET = 6;
const IF_TYPE_PPP = 23;
const IF_TYPE_LOOPBACK = 24;
const IF_TYPE_PROP_VIRTUAL = 53;    // Wintun and other virtual adapters
const IF_TYPE_WIFI = 71;
const IF_TYPE_TUNNEL = 131;

// IpAddress is one unicast address of an adapter.
struct IpAddress {
    str  ip;        // "192.168.1.20", "fe80::1c2b:..." (RFC 5952)
    int  prefix;    // the on-link prefix length
    bool v6;
}

// Adapter is one network adapter.
struct Adapter {
    int             index;          // the interface index (IPv4's, else IPv6's)
    u64             luid;           // the NET_LUID, as Wintun reports it
    str             name;           // the adapter's GUID, "{4D36E972-...}"
    str             friendlyName;   // "Ethernet", "Wi-Fi", as the user sees it
    str             description;    // the driver's description
    str             mac;            // "aa:bb:cc:dd:ee:ff", "" for adapters without one
    List<u8>        macBytes;
    int             mtu;
    int             kind;           // IF_TYPE_*
    bool            up;             // operational status up
    int             txSpeed;        // bits per second
    int             rxSpeed;
    List<IpAddress> addresses;
    List<str>       gateways;
}

// sockaddrText formats a SOCKADDR's address (AF_INET or AF_INET6).
fn sockaddrText(*u8 sa) : (str, bool) unsafe {
    if mem.isNull(sa) { return ("", false); }
    let fam = int(mem.cast<u16>(sa)[0]);
    var b = List<u8>();
    if fam == AF_INET_WIN {
        for i in 0..4 { ref b.push(sa[4 + i]); }
        return (ipText(b), false);
    }
    if fam == AF_INET6_WIN {
        for i in 0..16 { ref b.push(sa[8 + i]); }
        return (ipText(b), true);
    }
    ("", false)
}

fn hexByte(u8 v) : str {
    let d = "0123456789abcdef";
    let x = int(v);
    "{d.sub(x >> 4, (x >> 4) + 1)}{d.sub(x & 15, (x & 15) + 1)}"
}

// adapters lists the machine's network adapters, up or not.
fn adapters() : List<Adapter> ! WinError unsafe {
    // GAA_FLAG_SKIP_ANYCAST | SKIP_MULTICAST | SKIP_DNS_SERVER | INCLUDE_GATEWAYS
    let flags = u32(142);
    var u32 size = 16384;
    var buf = mem.null<u8>();
    var r = 0;
    var tries = 0;
    loop {
        buf = core.malloc(int(size));
        r = int(GetAdaptersAddresses(0, flags, mem.null<u8>(), buf, mem.addr(size)));
        if r != ERROR_BUFFER_OVERFLOW || tries == 4 { break; }
        core.free(buf);
        tries += 1;
    }
    defer core.free(buf);
    var out = List<Adapter>();
    if r == ERROR_NO_DATA { return out; }
    if r != 0 { return winErr("GetAdaptersAddresses", r); }
    // IP_ADAPTER_ADDRESSES_LH (x64): Length, IfIndex (4), Next (8),
    // AdapterName (16), FirstUnicastAddress (24), ..., Description (64),
    // FriendlyName (72), PhysicalAddress[8] (80), PhysicalAddressLength
    // (88), Flags, Mtu (96), IfType (100), OperStatus (104), Ipv6IfIndex
    // (108), ZoneIndices[16], FirstPrefix (176), TransmitLinkSpeed (184),
    // ReceiveLinkSpeed (192), FirstWinsServerAddress, FirstGatewayAddress
    // (208), Ipv4Metric, Ipv6Metric, Luid (224), ...
    var a = buf;
    while !mem.isNull(a) {
        let macLen = int(mem.cast<u32>(mem.offset(a, 88))[0]);
        var macBytes = List<u8>();
        var mac = StrBuf.new();
        var i = 0;
        while i < macLen && i < 8 {
            let v = a[80 + i];
            ref macBytes.push(v);
            if i > 0 { ref mac.writeByte(58); }
            ref mac.write(hexByte(v));
            i += 1;
        }
        var addrs = List<IpAddress>();
        // IP_ADAPTER_UNICAST_ADDRESS_LH: Length, Flags, Next (8), Address
        // { lpSockaddr (16), iSockaddrLength }, ..., OnLinkPrefixLength (56)
        var u = mem.cast<*u8>(mem.offset(a, 24))[0];
        while !mem.isNull(u) {
            let (ip, v6) = sockaddrText(mem.cast<*u8>(mem.offset(u, 16))[0]);
            if !ip.isEmpty() { ref addrs.push(IpAddress { ip: ip, prefix: int(u[56]), v6: v6 }); }
            u = mem.cast<*u8>(mem.offset(u, 8))[0];
        }
        // IP_ADAPTER_GATEWAY_ADDRESS_LH: Length, Reserved, Next (8), Address (16)
        var gws = List<str>();
        var g = mem.cast<*u8>(mem.offset(a, 208))[0];
        while !mem.isNull(g) {
            let (ip, v6) = sockaddrText(mem.cast<*u8>(mem.offset(g, 16))[0]);
            if !ip.isEmpty() { ref gws.push(ip); }
            g = mem.cast<*u8>(mem.offset(g, 8))[0];
        }
        let idx4 = int(mem.cast<u32>(mem.offset(a, 4))[0]);
        ref out.push(Adapter {
            index: idx4 != 0 ? idx4 : int(mem.cast<u32>(mem.offset(a, 108))[0]),
            luid: mem.cast<u64>(mem.offset(a, 224))[0],
            name: cstrOf(mem.cast<*u8>(mem.offset(a, 16))[0]),
            friendlyName: fromWideZ(mem.cast<*u16>(mem.offset(a, 72))[0]),
            description: fromWideZ(mem.cast<*u16>(mem.offset(a, 64))[0]),
            mac: ref mac.take(),
            macBytes: macBytes,
            mtu: int(mem.cast<u32>(mem.offset(a, 96))[0]),
            kind: int(mem.cast<u32>(mem.offset(a, 100))[0]),
            up: mem.cast<u32>(mem.offset(a, 104))[0] == 1,
            txSpeed: int(mem.cast<u64>(mem.offset(a, 184))[0] & u64(9223372036854775807)),
            rxSpeed: int(mem.cast<u64>(mem.offset(a, 192))[0] & u64(9223372036854775807)),
            addresses: addrs,
            gateways: gws,
        });
        a = mem.cast<*u8>(mem.offset(a, 8))[0];
    }
    out
}

fn cstrOf(*u8 p) : str unsafe {
    if mem.isNull(p) { return ""; }
    core.strFromBytes(p, core.strlen(p))
}
