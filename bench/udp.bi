import std.net;
import std.os;

// UDP over loopback, as a userspace WireGuard device's sockets carry it:
// one task sends 200000 datagrams of 1400 bytes to another, which
// receives them. The receiver acknowledges every 16th datagram and the
// sender keeps at most 64 unacknowledged, so the socket buffer never
// overflows and nothing is lost (a missed acknowledgement times out and
// the sender goes on). Prints the count received; with an argument, also
// the rate (packets/s, Gbit/s).
const PACKETS = 200000;
const SIZE = 1400;
const ACK_EVERY = 16;
const WINDOW = 64;

async fn receiver(net.UdpSocket s) : int ! net.NetError {
    var got = 0;
    var ack = List<u8>();
    ref ack.push(1);
    while got < PACKETS {
        match await s.recvFrom(1.s) {
            Ok(d) => {
                if d.data.len == SIZE {
                    got += 1;
                    if got % ACK_EVERY == 0 { await s.sendTo(ack, d.from)?; }
                }
            },
            Err(e) => { break; },
        }
    }
    got
}

fn main() : void ! net.NetError {
    let rx = net.udpBind("127.0.0.1:0")?;
    let tx = net.udpBind("127.0.0.1:0")?;
    let to = net.resolveAddr("127.0.0.1:{rx.port()}")?;
    var pkt = List<u8>();
    for i in 0..SIZE { ref pkt.push(u8.wrap(i)); }
    let t0 = core.nowNanos();
    let r = spawn receiver(rx);
    var sent = 0;
    var acked = 0;
    while sent < PACKETS {
        while sent - acked * ACK_EVERY >= WINDOW {
            match await tx.recvFrom(200.ms) {
                Ok(d) => { acked += 1; },
                Err(e) => { acked = sent / ACK_EVERY; },
            }
        }
        pkt[0] = u8.wrap(sent);
        await tx.sendTo(pkt, to)?;
        sent += 1;
    }
    let got = await r?;
    let dt = float(core.nowNanos() - t0) / 1e9;
    print("received {got} of {PACKETS}");
    if os.args().len() > 1 {
        print("{float(got) / dt} packets/s, {float(got) * float(SIZE) * 8.0 / dt / 1e9} Gbit/s");
    }
}
