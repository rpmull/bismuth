import std.net;
import std.os;

// UDP over loopback, as a userspace WireGuard device's sockets carry it:
// one task sends 200000 datagrams of 1400 bytes to another, which
// receives them. The receiver acknowledges every 16th datagram and the
// sender keeps at most 64 unacknowledged, so the socket buffer never
// overflows and nothing is lost (a missed acknowledgement times out and
// the sender goes on). Both sides move datagrams in batches
// (net.Datagrams: recvmmsg and sendmmsg on Linux) and allocate nothing
// per datagram. Prints the count received; with an argument, also the
// rate (packets/s, Gbit/s).
const PACKETS = 200000;
const SIZE = 1400;
const ACK_EVERY = 16;
const WINDOW = 64;

async fn receiver(net.UdpSocket s) : int ! net.NetError {
    var got = 0;
    var batch = net.Datagrams.new(WINDOW);
    var ack = List<u8>();
    ref ack.push(1);
    while got < PACKETS {
        match await s.recvBatch(ref batch, 1.s) {
            Ok(n) => {
                for i in 0..n {
                    if batch.bytes(i).len == SIZE {
                        got += 1;
                        if got % ACK_EVERY == 0 { await s.sendTo(ack, batch.from(i))?; }
                    }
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
    var out = net.Datagrams.new(ACK_EVERY);
    var acks = net.Datagrams.new(WINDOW, 16);
    let t0 = core.nowNanos();
    let r = spawn receiver(rx);
    var sent = 0;
    var acked = 0;
    while sent < PACKETS {
        // wait for room for a whole batch in the window
        while sent - acked * ACK_EVERY > WINDOW - ACK_EVERY {
            match await tx.recvBatch(ref acks, 200.ms) {
                Ok(n) => { acked += n; },
                Err(e) => { acked = sent / ACK_EVERY; },
            }
        }
        ref out.clear();
        while out.len() < out.capacity() && sent < PACKETS {
            pkt[0] = u8.wrap(sent);
            ref out.push(pkt, to);
            sent += 1;
        }
        await tx.sendBatch(out)?;
    }
    let got = await r?;
    let dt = float(core.nowNanos() - t0) / 1e9;
    print("received {got} of {PACKETS}");
    if os.args().len() > 1 {
        print("{float(got) / dt} packets/s, {float(got) * float(SIZE) * 8.0 / dt / 1e9} Gbit/s");
    }
}
