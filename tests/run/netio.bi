import net;

struct PlayerState packed(be) {
    u16  id;
    vec3 pos;
}
comptime assert sizeof(PlayerState) == 14;
comptime assert offsetof(PlayerState, pos) == 2;

struct Chat {
    str from;
    List<int> nums;
    int? score;
}

async fn serve(int n) : int ! net.NetError -> {
    var server = net.listen("127.0.0.1:7781")?;
    var got = 0;
    for await msg in server.messages<PlayerState>() {
        print("server got {msg.id} at {msg.pos.xz}");
        got += 1;
        if got == n { break; }
    }
    got
}

fn main() : void ! net.NetError -> {
    let s = PlayerState { id: 258, pos: vec3(1, 2, 3) };
    print("bytes {s.bytes():hex}");
    let back = PlayerState.fromBytes(s.bytes()).expect("decode");
    print("roundtrip {back.id} {back.pos}");

    var b = StrBuf.new();
    core.encode(Chat { from: "ryan", nums: [1, 2, 3], score: 7 }, ref b);
    var pos = 0;
    let c = core.decode<Chat>(b.rawData(), b.len, ref pos).expect("chat");
    print("chat {c.from} {c.nums} {c.score}");

    let task = spawn serve(2);
    time_wait();
    let conn = await net.connect("127.0.0.1:7781")?;
    await conn.send(s)?;
    await conn.send(PlayerState { id: 9, pos: vec3(4, 5, 6) })?;
    let r = await task;
    print("served {r}");
}

fn time_wait() -> { sleep(100.ms); }
