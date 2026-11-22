// sessions_test.bi: the session table and the frame format, tested with
// made-up addresses and times. No sockets are opened. Run it with
// `bic run sessions_test.bi`; a failed assert exits non-zero.

import std.net;
import sessions;
import wire;

fn main() : void ! net.NetError {
    let ann = net.resolveAddr("127.0.0.1:4001")?;
    let bob = net.resolveAddr("127.0.0.1:4002")?;

    var t = sessions.Sessions.new(1000);          // forget after 1 s idle
    let a = ref t.open(ann, 0);
    let b = ref t.open(bob, 0);
    assert(a != b, "two clients get two sessions");
    assert(ref t.open(ann, 500) == a, "a known client keeps its session");
    assert((t.clientOf(b)?.str() ?? "") == bob.str(), "a session finds its client");

    let gone = ref t.expire(1200);                // ann was seen at 500, bob at 0
    assert(gone.len() == 1 && gone[0] == b, "only the idle session expires");
    assert(t.len() == 1, "one left");

    let f = wire.data(a, "ping".bytes());
    let back = wire.decode(wire.encode(f)).expect("a frame survives the round trip");
    assert(back.session == a && back.payload == "ping".bytes(), "same frame back");
    assert(wire.decode([1, 2, 3]).isErr(), "three bytes are not a frame");

    print("sessions and frames: ok");
}
