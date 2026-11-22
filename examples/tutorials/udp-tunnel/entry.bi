// entry.bi: the end of the tunnel that local programs talk to. Every
// datagram a local client sends it is wrapped in a frame and sent to the
// exit; every frame that comes back is unwrapped and sent to its client.

import std.net;
import std.time;
import wire;
import sessions;

// Entry holds the open sockets and the session table. Opening and running
// are separate steps: open can fail before anything starts, and a test
// can read the ports in between.
struct Entry {
    net.UdpSocket local;      // local clients send here
    net.UdpSocket tunnel;     // frames to and from the exit
    net.Addr exit;
    Mutex<sessions.Sessions> table;
}

fn open(str listen, str exit, int idleMs = 30000) : Entry ! net.NetError {
    Entry {
        local: net.udpBind(listen)?,
        tunnel: net.udpBind("0.0.0.0:0")?,
        exit: net.resolveAddr(exit)?,
        table: Mutex<sessions.Sessions>(sessions.Sessions.new(idleMs)),
    }
}

// serve runs both directions until a socket fails or the task is
// cancelled. Copies of an Entry share its sockets and its table.
async fn serve(Entry e) : void ! net.NetError {
    let back = spawn toClients(e);
    await toTunnel(e)?;
    await back
}

// toTunnel: local client -> frame -> exit.
async fn toTunnel(view Entry e) : void ! net.NetError {
    var lastSweep = time.unixMillis();
    loop {
        match await e.local.recvFrom(1.s) {
            Ok(d) => {
                let now = time.unixMillis();
                var u16 id = 0;
                e.table.lock(s => { id = ref s.open(d.from, now); });
                await e.tunnel.sendTo(wire.encode(wire.data(id, d.data)), e.exit)?;
            },
            Err(err) => match err {
                Timeout => {},                 // quiet second: fall through to the sweep
                _ => { return err; },
            },
        }
        let now = time.unixMillis();
        if now - lastSweep >= 1000 {
            lastSweep = now;
            var List<u16> gone = [];
            e.table.lock(s => { gone = ref s.expire(now); });
            for id in gone {
                await e.tunnel.sendTo(wire.encode(wire.close(id)), e.exit)?;
            }
        }
    }
}

// toClients: exit -> frame -> local client.
async fn toClients(Entry e) : void ! net.NetError {
    loop {
        let d = await e.tunnel.recvFrom()?;
        if d.from.str() != e.exit.str() { continue; }     // only the exit may answer
        let f = match wire.decode(d.data) {
            Ok(f) => f,
            Err(bad) => {
                eprint("entry: dropped a bad frame: {bad}");
                continue;
            },
        };
        var net.Addr? client = null;
        e.table.lock(s => { client = s.clientOf(f.session); });
        let to = client;
        if to == null { continue; }                        // expired meanwhile
        match f.kind {
            Data => { await e.local.sendTo(f.payload, to)?; },
            Close => { e.table.lock(s => { ref s.close(f.session); }); },
        }
    }
}
