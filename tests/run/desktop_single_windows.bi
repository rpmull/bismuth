// std.desktop.single: this program becomes the primary instance, then
// starts itself again with --second; that launch finds the primary, hands
// it its arguments and working folder, and exits 0. A launch from this
// same process is a later instance too. After release the next acquire
// is the primary again. Frames and Event.User data round-trip.
import std.desktop;
import std.desktop.single;
import std.os;
import std.os.process;

fn second(str id) {
    match single.acquire(id, { args: ["demo", "hello world", "--flag=1"] }) {
        Ok(i) => match i {
            Secondary => os.exit(0),
            Primary(p) => {
                eprint("the second launch became the primary");
                os.exit(2);
            },
        },
        Err(e) => {
            eprint("second launch: {e}");
            os.exit(3);
        },
    }
}

fn main() {
    let args = os.args();
    if args.len() > 2 && args[1] == "--second" { return second(args[2]); }

    let id = "dev.bismuth.test-single-{os.pid()}";
    let p = match single.acquire(id).expect("acquire") {
        Primary(p) => p,
        Secondary => panic("the first launch is not the primary"),
    };
    print("first launch: primary");

    let r = process.run([args[0], "--second", id]).expect("start the second launch");
    print("second launch exits {r.status.code ?? -1}{r.stderr.trim()}");
    let m = p.messages().recvTimeout(10.s);
    if m == null { panic("the primary got no message"); }
    print("the primary got {m.args}");
    assert(m.cwd == os.currentDir().expect("currentDir"), "the second launch's folder: {m.cwd}");
    print("its working folder: the same");

    // a later acquire in this process is a later instance as well
    match single.acquire(id, { args: ["again"] }).expect("acquire again") {
        Primary(q) => panic("a second acquire became the primary"),
        Secondary => {},
    }
    let m2 = p.messages().recvTimeout(10.s);
    print("then {m2?.args ?? []}");

    // released: the next one is the primary
    p.release();
    match single.acquire(id).expect("acquire after release") {
        Primary(q) => {
            print("after release: primary again");
            q.release();
        },
        Secondary => panic("still a primary after release"),
    }

    // the frame, and what forward posts
    let msg = single.Message { args: ["a \"quoted\" arg", "ünïcode"], cwd: "/tmp/x y" };
    let f = single.frame(msg);
    let n = single.frameLength(f) ?? -1;
    assert(n == f.len() - 8, "frame length");
    var List<u8> body = [];
    for i in 8..f.len() { ref body.push(f[i]); }
    let back = single.parseMessage(single.bytesText(body));
    assert(back != null && back.args == msg.args && back.cwd == msg.cwd, "frame round trip");
    let List<u8> bad = [66, 83, 73, 50, 0, 0, 0, 0];
    assert(single.frameLength(bad) == null, "another magic");
    assert((single.decode("{single.USER_PREFIX}{single.messageJson(msg)}")?.cwd ?? "") == "/tmp/x y", "decode");
    assert(single.decode("tick 1") == null, "other User data");
    print("frames: ok");

    match single.acquire("bad/id") {
        Ok(i) => panic("a bad app id was taken"),
        Err(e) => print("bad id: {e}"),
    }
}
