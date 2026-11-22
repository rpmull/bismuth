// exit.bi: the far end of the tunnel. It unwraps each frame and sends
// the datagram to the target from a socket of its own per session, so the
// target's replies can be told apart and sent back down the right session.

import std.net;
import std.time;
import wire;

struct Exit {
    net.UdpSocket tunnel;     // frames from and to the entry
    net.Addr target;          // where unwrapped datagrams go
    int idleMs = 60000;
}

// Upstream is one session's way to the target.
struct Upstream {
    net.UdpSocket sock;
    Task<void ! net.NetError> pump;    // reads the target's replies
    int lastSeenMs;
}

fn open(str listen, str target, int idleMs = 60000) : Exit ! net.NetError {
    Exit {
        tunnel: net.udpBind(listen)?,
        target: net.resolveAddr(target)?,
        idleMs: idleMs,
    }
}

// serve owns the upstream table: only this task touches it, so it needs
// no lock. Each pump task only reads its own socket and writes frames.
async fn serve(Exit x) : void ! net.NetError {
    var ups = Map<u16, Upstream>();
    var lastSweep = time.unixMillis();
    loop {
        match await x.tunnel.recvFrom(1.s) {
            Ok(d) => {
                match wire.decode(d.data) {
                    Ok(f) => await handle(x, ref ups, f, d.from)?,
                    Err(bad) => eprint("exit: dropped a bad frame: {bad}"),
                }
            },
            Err(err) => match err {
                Timeout => {},
                _ => { return err; },
            },
        }
        let now = time.unixMillis();
        if now - lastSweep >= 1000 {
            lastSweep = now;
            var List<u16> idle = [];
            for id, u in ups {
                if now - u.lastSeenMs > x.idleMs { ref idle.push(id); }
            }
            for id in idle { forget(ref ups, id); }
        }
    }
}

async fn handle(view Exit x, ref Map<u16, Upstream> ups, wire.Frame f, view net.Addr entry) : void ! net.NetError {
    match f.kind {
        Close => forget(ref ups, f.session),
        Data => {
            let now = time.unixMillis();
            let known = ups.get(f.session);
            let u = if known != null { known } else {
                let sock = net.udpBind("0.0.0.0:0")?;      // a new session
                Upstream { sock: sock, pump: spawn pump(sock, x.tunnel, entry, f.session), lastSeenMs: now }
            };
            ref ups.set(f.session, Upstream { sock: u.sock, pump: u.pump, lastSeenMs: now });
            await u.sock.sendTo(f.payload, x.target)?;
        },
    }
}

fn forget(ref Map<u16, Upstream> ups, u16 id) {
    let u = ups.get(id);
    if u == null { return; }
    u.pump.cancel();
    u.sock.close();
    ref ups.remove(id);
}

// pump: target -> frame -> entry, for one session.
async fn pump(net.UdpSocket up, net.UdpSocket tunnel, net.Addr entry, u16 session) : void ! net.NetError {
    loop {
        let d = await up.recvFrom()?;
        await tunnel.sendTo(wire.encode(wire.data(session, d.data)), entry)?;
    }
}
