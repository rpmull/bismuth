// demo.bi: the whole tunnel in one process, over loopback. A target that
// shouts back what it hears, an exit in front of it, an entry, and two
// clients that only know the entry's address.

import std.net;
import entry;
import exit;

// upperEcho is the target: it answers each datagram in capitals.
async fn upperEcho(net.UdpSocket sock) : void ! net.NetError {
    loop {
        let d = await sock.recvFrom()?;
        await sock.sendTo(text(d.data).toUpper().bytes(), d.from)?;
    }
}

fn text(view List<u8> bytes) : str {
    var b = StrBuf.new();
    for x in bytes { ref b.writeByte(x); }
    b.str()
}

async fn ask(str who, net.UdpSocket sock, view net.Addr to, str msg) : void ! net.NetError {
    await sock.sendTo(msg.bytes(), to)?;
    let reply = await sock.recvFrom(2.s)?;
    print("{who} sent {msg:?}, got {text(reply.data):?}");
}

async fn run() : void ! net.NetError {
    let target = net.udpBind("127.0.0.1:0")?;
    let x = exit.open("127.0.0.1:0", "127.0.0.1:{target.port()}")?;
    let e = entry.open("127.0.0.1:0", "127.0.0.1:{x.tunnel.port()}")?;

    // the three servers run until run() returns, which cancels them
    let t1 = spawn upperEcho(target);
    let t2 = spawn exit.serve(x);
    let t3 = spawn entry.serve(e);

    let door = net.resolveAddr("127.0.0.1:{e.local.port()}")?;
    let ann = net.udpBind("127.0.0.1:0")?;
    let bob = net.udpBind("127.0.0.1:0")?;
    await ask("ann", ann, door, "hello")?;
    await ask("bob", bob, door, "tunnels are fun")?;
    await ask("ann", ann, door, "same session again")?;

    var open = 0;
    e.table.lock(s => { open = s.len(); });
    print("the entry has {open} sessions");
}
