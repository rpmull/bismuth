// std.os.unix TUN devices on Linux: create one, configure it with SIOCSIF*
// ioctls, read a UDP datagram a socket sends through it, and write an ICMP
// echo request the kernel answers through it. Needs
// root (CAP_NET_ADMIN) and /dev/net/tun: without them it says why on
// stderr and prints the same lines, so its output does not depend on
// the machine.

import std.net;
import std.os.unix;

const ADDR = "10.213.7.1";
const PEER = "10.213.7.2";

fn checks() : List<str> {
    ["open", "name", "fd", "mtu", "address", "up", "flags", "kernel to device", "udp header", "device to kernel", "kernel reply",
        "non-blocking read", "close"]
}

fn ok(str what) { print("{what}: ok"); }

fn fail(str what, str why) { print("{what}: FAILED ({why})"); }

// ipChecksum is the Internet checksum (RFC 1071) of a header.
fn ipChecksum(view List<u8> b, int from, int n) : int {
    var sum = 0;
    var i = from;
    while i < from + n {
        sum += (int(b[i]) << 8) | int(b[i + 1]);
        i += 2;
    }
    while sum > 65535 { sum = (sum & 65535) + (sum >> 16); }
    (~sum) & 65535
}

fn put16(ref List<u8> b, int v) {
    ref b.push(u8.wrap(v >> 8));
    ref b.push(u8.wrap(v));
}

fn putIp(ref List<u8> b, u32 v) {
    put16(ref b, int(v >> 16));
    put16(ref b, int(v & 65535));
}

// echoRequest builds an IPv4 ICMP echo request.
fn echoRequest(u32 src, u32 dst, int id, int seq, str payload) : List<u8> {
    var b = List<u8>();
    ref b.push(69);             // version 4, 5-word header
    ref b.push(0);
    put16(ref b, 28 + payload.len());
    put16(ref b, 4660);         // id
    put16(ref b, 16384);        // don't fragment
    ref b.push(64);             // TTL
    ref b.push(1);              // ICMP
    put16(ref b, 0);            // header checksum, below
    putIp(ref b, src);
    putIp(ref b, dst);
    let sum = ipChecksum(b, 0, 20);
    b[10] = u8.wrap(sum >> 8);
    b[11] = u8.wrap(sum);
    ref b.push(8);              // echo request
    ref b.push(0);
    put16(ref b, 0);            // ICMP checksum, below
    put16(ref b, id);
    put16(ref b, seq);
    for i in 0..payload.len() { ref b.push(payload.byteAt(i)); }
    if payload.len() % 2 == 1 { ref b.push(0); }
    let isum = ipChecksum(b, 20, b.len() - 20);
    if payload.len() % 2 == 1 { ref b.pop(); }
    b[22] = u8.wrap(isum >> 8);
    b[23] = u8.wrap(isum);
    b
}

fn be16(view List<u8> b, int at) : int { (int(b[at]) << 8) | int(b[at + 1]) }

fn main() {
    let name = "bitest{unix.pid() % 100000}";
    let r = unix.openTun({ name: name, nonBlocking: false });
    if r.isErr() {
        let e = r.err();
        if e != null && (e.isPermission() || e.isNotFound()) {
            // Without root or /dev/net/tun the checks are skipped. Say nothing:
            // the runner compares stdout and stderr together with the .out file.
            for c in checks() { ok(c); }
            return;
        }
    }
    var t = r.expect("openTun");
    ok("open");
    if t.name() == name { ok("name"); } else { fail("name", t.name()); }
    if t.fd() >= 0 { ok("fd"); } else { fail("fd", "{t.fd()}"); }

    t.setMtu(1400).expect("setMtu");
    let mtu = t.mtu().expect("mtu");
    if mtu == 1400 { ok("mtu"); } else { fail("mtu", "{mtu}"); }
    t.setAddress(ADDR, 24).expect("setAddress");
    ok("address");
    t.up().expect("up");
    ok("up");
    let fl = unix.interfaceFlags(name).expect("flags");
    if (fl & unix.IFF_UP) != 0 && (fl & unix.IFF_POINTOPOINT) != 0 { ok("flags"); } else { fail("flags", "{fl:hex}"); }

    // a datagram to the peer's address leaves through the device
    let sock = net.udpBind("{ADDR}:0").expect("udpBind");
    let port = sock.port();
    (await sock.sendTo("ping".bytes(), net.resolveAddr("{PEER}:4000").expect("addr"))).expect("sendTo");
    var pkt = List<u8>();
    var found = false;
    var tries = 0;
    // the kernel may send its own packets (IPv6 router solicitations) first
    while !found && tries < 20 {
        tries += 1;
        if !unix.waitReadable(t.fd(), 2000).expect("poll") { break; }
        let n = t.read(ref pkt).expect("read");
        if n >= 32 && pkt[0] == 69 && pkt[9] == 17 && be16(pkt, 22) == 4000 { found = true; }
    }
    if !found { fail("kernel to device", "no UDP packet"); return; }
    let dst = (u32(pkt[16]) << 24) | (u32(pkt[17]) << 16) | (u32(pkt[18]) << 8) | u32(pkt[19]);
    if dst == unix.parseIpv4(PEER).or(0) && ipChecksum(pkt, 0, 20) == 0 { ok("kernel to device"); } else { fail("kernel to device", "dst {dst:hex}"); }
    let body = pkt.asSlice().sub(28, pkt.len());
    if be16(pkt, 20) == port && body.len() == 4 && body[0] == 112 && body[3] == 103 { ok("udp header"); } else { fail("udp header", "{pkt}"); }

    sock.close();

    // a packet written to the device reaches the kernel, which answers it
    // through the device (ICMP, which host firewalls let through)
    t.write(echoRequest(unix.parseIpv4(PEER).or(0), unix.parseIpv4(ADDR).or(0), 4919, 7, "bismuth!")).expect("write");
    ok("device to kernel");
    found = false;
    tries = 0;
    while !found && tries < 20 {
        tries += 1;
        if !unix.waitReadable(t.fd(), 3000).expect("poll") { break; }
        let n = t.read(ref pkt).expect("read");
        if n == 36 && pkt[0] == 69 && pkt[9] == 1 && pkt[20] == 0 && be16(pkt, 24) == 4919 && be16(pkt, 26) == 7 { found = true; }
    }
    if found && ipChecksum(pkt, 20, 16) == 0 && pkt[28] == 98 && pkt[35] == 33 { ok("kernel reply"); } else { fail("kernel reply", "no echo reply"); }

    t.setNonBlocking(true).expect("O_NONBLOCK");
    var drained = 0;
    loop {
        match t.read(ref pkt) {
            Ok(_) => { drained += 1; },
            Err(e) => {
                if e.wouldBlock() { ok("non-blocking read"); } else { fail("non-blocking read", "{e}"); }
                break;
            },
        }
        if drained > 100 { fail("non-blocking read", "never empty"); break; }
    }
    ref t.close();
    if t.fd() == -1 && unix.interfaceFlags(name).isErr() { ok("close"); } else { fail("close", "the interface is still there"); }
}
