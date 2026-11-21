// TUN devices: virtual network interfaces whose packets this program reads
// and writes, as VPNs and overlay networks use. Linux opens /dev/net/tun
// (TUN or TAP, tun_linux.bi); macOS connects a utun control socket (TUN
// only, tun_darwin.bi). Creating one needs root or CAP_NET_ADMIN.
//
//   var t = unix.openTun({ name: "phos0" })?;
//   defer ref t.close();
//   t.setMtu(1420)?;
//   t.setAddress("10.7.0.1", 24)?;
//   t.up()?;
//   var pkt = List<u8>();
//   loop {
//       t.read(ref pkt)?;           // one IP packet
//       ...
//   }
//
// Interfaces are configured with SIOCSIF* ioctls on an AF_INET datagram
// socket; the same calls work on any interface by name.

// TunKind: a TUN device carries IP packets, a TAP device Ethernet frames.
enum TunKind { Tun, Tap }

struct TunOptions {
    // The interface name: on Linux an exact name or a pattern such as
    // "tun%d" ("" lets the kernel pick); on macOS "utunN" or "" for the
    // next free utun.
    str     name        = "";
    TunKind kind        = .Tun;
    // Keep the 4-byte header in front of each packet: Linux's struct
    // tun_pi (flags, EtherType), macOS's address family. Without it (the
    // default) read and write deal in bare packets on both systems.
    bool    packetInfo  = false;
    bool    nonBlocking = false;     // read fails with wouldBlock() instead of waiting
    bool    multiQueue  = false;     // Linux: IFF_MULTI_QUEUE, open the name again for more queues
}

// Tun is an open TUN or TAP device. fd() can be polled for readability.
// Close it with close() (or defer).
struct Tun {
    priv i32  fd;
    priv str  ifname;
    priv bool header;   // macOS: add and strip utun's family header here
}

// Interface flags (SIOCGIFFLAGS), the same on Linux and macOS.
const IFF_UP = 1;
const IFF_BROADCAST = 2;
const IFF_LOOPBACK = 8;
const IFF_POINTOPOINT = 16;
const IFF_RUNNING = 64;

// The largest packet read takes: TUN's 64 KiB limit and a header.
const TUN_READ_MAX = 65540;

impl Tun {
    // fd is the device's descriptor, for poll.
    fn fd(view self) : i32 { self.fd }

    // name is the interface's name, as the kernel gave it ("tun0", "utun4").
    fn name(view self) : str { self.ifname }

    // read waits for one packet and puts it in buf (replacing what was
    // there), returning its length. buf keeps its storage, so a loop
    // reusing one buffer does not allocate.
    fn read(view self, ref List<u8> buf) : int ! SysError unsafe {
        let p = spareBytes(ref buf, TUN_READ_MAX);
        let cap = buf.capacity();
        let n = tunRead(self.fd, self.header, p, TUN_READ_MAX);
        if n < 0 { return lastError("read {self.ifname}"); }
        fillList(ref buf, p, n, cap);
        n
    }

    // write sends one packet (one frame for TAP).
    fn write(view self, view List<u8> packet) : void ! SysError unsafe {
        let s = packet.asSlice();
        if tunWrite(self.fd, self.header, s.data(), s.len()) < 0 { return lastError("write {self.ifname}"); }
    }

    fn setNonBlocking(view self, bool on) : void ! SysError { setNonBlocking(self.fd, on) }

    fn mtu(view self) : int ! SysError { interfaceMtu(self.ifname) }
    fn setMtu(view self, int mtu) : void ! SysError { setInterfaceMtu(self.ifname, mtu) }

    // up and down set the interface's IFF_UP flag.
    fn up(view self) : void ! SysError { setInterfaceUp(self.ifname, true) }
    fn down(view self) : void ! SysError { setInterfaceUp(self.ifname, false) }

    // setAddress gives the interface an IPv4 address and prefix length.
    fn setAddress(view self, str ip, int prefix) : void ! SysError { setInterfaceAddress(self.ifname, ip, prefix) }

    fn close(ref self) unsafe {
        if self.fd >= 0 {
            c_close(self.fd);
            self.fd = -1;
        }
    }

    fn format(view self, ref StrBuf b, str spec) { ref b.write("Tun({self.ifname})"); }
}

// ---------------------------------------------------------------- interfaces

// ifreqInit zeroes a struct ifreq (64 bytes of room) and puts the
// interface's name in it.
fn ifreqInit(*u8 p, view str name, str call) : void ! SysError unsafe {
    if name.isEmpty() || name.len() >= 16 { return sysErr("{call}: bad interface name \"{name}\"", EINVAL); }
    memset(p, 0, 64);
    memcpy(p, name.cstr(), name.len());
}

// ifreqIoctl runs one SIOC* request with an ifreq on an AF_INET datagram
// socket, which is how interfaces are configured.
fn ifreqIoctl(*u8 ifr, view str name, u64 request, str call) : void ! SysError unsafe {
    let s = c_socket(AF_INET, SOCK_DGRAM, 0);
    if s < 0 { return lastError("socket"); }
    let r = c_ioctl(s, request, ifr);
    let e = errno();
    c_close(s);
    if r < 0 { return sysErr("{call} {name}", e); }
}

// interfaceFlags is an interface's IFF_* flags.
fn interfaceFlags(str name) : int ! SysError unsafe {
    var [8]u64 raw;
    let p = mem.cast<u8>(mem.addr(raw));
    ifreqInit(p, name, "SIOCGIFFLAGS")?;
    ifreqIoctl(p, name, SIOCGIFFLAGS, "ioctl(SIOCGIFFLAGS)")?;
    int(mem.cast<u16>(mem.offset(p, 16))[0])
}

// setInterfaceUp sets or clears IFF_UP, keeping the other flags.
fn setInterfaceUp(str name, bool up) : void ! SysError unsafe {
    let fl = interfaceFlags(name)?;
    let want = up ? fl | IFF_UP : fl & ~IFF_UP;
    if want == fl { return; }
    var [8]u64 raw;
    let p = mem.cast<u8>(mem.addr(raw));
    ifreqInit(p, name, "SIOCSIFFLAGS")?;
    mem.cast<u16>(mem.offset(p, 16))[0] = u16.wrap(want);
    ifreqIoctl(p, name, SIOCSIFFLAGS, "ioctl(SIOCSIFFLAGS)")?;
}

fn interfaceMtu(str name) : int ! SysError unsafe {
    var [8]u64 raw;
    let p = mem.cast<u8>(mem.addr(raw));
    ifreqInit(p, name, "SIOCGIFMTU")?;
    ifreqIoctl(p, name, SIOCGIFMTU, "ioctl(SIOCGIFMTU)")?;
    int(mem.cast<i32>(mem.offset(p, 16))[0])
}

fn setInterfaceMtu(str name, int mtu) : void ! SysError unsafe {
    if mtu < 68 || mtu > 65535 { return sysErr("SIOCSIFMTU: MTU {mtu} out of range", EINVAL); }
    var [8]u64 raw;
    let p = mem.cast<u8>(mem.addr(raw));
    ifreqInit(p, name, "SIOCSIFMTU")?;
    mem.cast<i32>(mem.offset(p, 16))[0] = i32.wrap(mtu);
    ifreqIoctl(p, name, SIOCSIFMTU, "ioctl(SIOCSIFMTU)")?;
}

// putIpv4 writes an address's four bytes, most significant first.
fn putIpv4(*u8 p, u32 v) unsafe {
    p[0] = u8.wrap(int(v >> 24));
    p[1] = u8.wrap(int(v >> 16));
    p[2] = u8.wrap(int(v >> 8));
    p[3] = u8.wrap(int(v));
}
