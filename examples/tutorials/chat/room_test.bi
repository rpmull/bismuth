// room_test.bi: the room's rules and the protocol, with no sockets.
// Run it with `bic run room_test.bi`.

import proto;
import room;

// expect checks deliveries against the lines they should become.
fn expect(view List<room.Delivery> ds, List<str> want) {
    let got = ds.map(d => "{d.to}: {proto.encodeToClient(d.msg)}");
    assert(got == want, "got {got}, want {want}");
}

fn main() {
    var r = room.Room {};
    ref r.connect(1);
    ref r.connect(2);

    let said = ref r.handle(1, proto.ToServer.Say("too early"));
    expect(said, ["1: PROBLEM pick a name first: NICK <name>"]);

    let a = ref r.handle(1, proto.ToServer.Nick("ann"));
    expect(a, ["1: WELCOME ann 1"]);
    let b = ref r.handle(2, proto.ToServer.Nick("bob"));
    expect(b, ["1: JOINED bob", "2: WELCOME bob 2"]);

    let taken = ref r.handle(2, proto.ToServer.Nick("ann"));
    expect(taken, ["2: PROBLEM ann is taken"]);

    let left = ref r.disconnect(1);
    expect(left, ["2: LEFT ann"]);

    // every message survives the trip through text
    let List<proto.ToServer> up = [.Nick("cy"), .Say("hello there"), .Quit];
    for m in up {
        assert(proto.parseToServer(proto.encodeToServer(m)).expect("parses") == m, "{m}");
    }
    assert(proto.parseToServer("SAY").isErr(), "SAY needs text");
    assert(!proto.validName("a b"), "no spaces in names");

    print("room and protocol: ok");
}
