// server.bi: sockets and tasks around the room. One task owns the room
// (no locks: nothing else can reach it). Each connection has a reader
// task that turns lines into events, and a writer task that sends the
// lines the room addresses to it.

import std.net;
import proto;
import room;

enum Event {
    Connected(int id, Chan<str> out),
    Got(int id, proto.ToServer msg),
    Gone(int id),
}

// owner runs the room until the inbox is closed.
fn owner(Chan<Event> inbox) {
    var r = room.Room {};
    var outs = Map<int, Chan<str>>();
    for ev in inbox {
        var List<room.Delivery> todo = [];
        var int? hangUp = null;
        match ev {
            Connected(id, out) => {
                ref outs.set(id, out);
                ref r.connect(id);
            },
            Got(id, msg) => {
                todo = ref r.handle(id, msg);
                match msg {
                    Quit => { hangUp = id; },
                    _ => {},
                }
            },
            Gone(id) => {
                todo = ref r.disconnect(id);
                hangUp = id;
            },
        }
        for d in todo {
            let out = outs.get(d.to);
            if out != null { out.send(proto.encodeToClient(d.msg)); }
        }
        let gone = hangUp;
        if gone != null {
            let out = outs.get(gone);
            if out != null {
                out.close();                  // its writer finishes, then the socket closes
                ref outs.remove(gone);
            }
        }
    }
}

async fn serve(net.Listener l) : void ! net.NetError {
    let inbox = Chan<Event>(64);
    let room = spawn owner(inbox);
    var conns = List<Task<void>>();
    var nextId = 1;
    loop {
        let s = await l.accept()?;
        conns = conns.filter(t => !t.done());     // forget finished connections
        ref conns.push(spawn connection(nextId, s, inbox));
        nextId += 1;
    }
}

async fn connection(int id, net.Stream s, Chan<Event> inbox) {
    let out = Chan<str>(32);
    inbox.send(Event.Connected(id, out));
    let writer = spawn writeLines(s, out);
    loop {
        let line = match await s.readLine() {
            Ok(l) => l,
            Err(_) => { break; },                  // closed or failed: either way, gone
        };
        match proto.parseToServer(line) {
            Ok(msg) => inbox.send(Event.Got(id, msg)),
            Err(e) => out.send(proto.encodeToClient(proto.ToClient.Problem("can't read that: {e}"))),
        }
    }
    inbox.send(Event.Gone(id));
    let ignored = await writer;
    s.close();
}

async fn writeLines(net.Stream s, Chan<str> out) : void ! net.NetError {
    for line in out { await s.writeText("{line}\n")?; }
    s.shutdown(.Write)?;                           // tell the client we're done
}
