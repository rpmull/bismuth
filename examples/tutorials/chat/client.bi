// client.bi: a connection to a chat server, as three calls: connect
// (which also picks the name), send and next. The terminal and the demo
// are both built on these.

import std.net;
import proto;

enum ChatError {
    from net.NetError,
    from proto.ProtoError,
    Refused(str why),
}

struct Conn {
    net.Stream s;
    str name;
    int online = 0;           // people in the room when we arrived
}

// message is an error as a person should read it.
fn message(ChatError e) : str {
    match e {
        Refused(why) => why,
        _ => "{e}",
    }
}

// connect opens a connection and asks for a name; it returns once the
// server has welcomed us, or with Refused when it said no.
async fn connect(str addr, str name) : Conn ! ChatError {
    if !proto.validName(name) { return ChatError.Refused("{name:?} isn't a valid name"); }
    let s = await net.tcpConnect(addr, 5.s)?;
    let c = Conn { s: s, name: name };
    await send(c, proto.ToServer.Nick(name))?;
    match await next(c)? {
        Welcome(_, online) => Conn { s: s, name: name, online: online },
        Problem(why) => {
            s.close();
            ChatError.Refused(why)
        },
        _ => ChatError.Refused("the server didn't welcome us"),
    }
}

async fn send(view Conn c, proto.ToServer m) : void ! ChatError {
    await c.s.writeText("{proto.encodeToServer(m)}\n")?;
}

async fn next(view Conn c) : proto.ToClient ! ChatError {
    let line = await c.s.readLine()?;
    proto.parseToClient(line)?
}
