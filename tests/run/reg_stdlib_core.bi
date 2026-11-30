import std.sync;
import std.stream;
import std.net;
import std.collections;
import std.text.regex;

async fn holdMulti(sync.Semaphore sem, int n, Chan<int> log, int id) {
    sem.acquire(n);
    log.send(id);
    sem.release(n);
}

async fn acceptOne(net.Listener l) {
    let _ = await l.accept();
}

fn strFromBytes(view List<u8> b) : str unsafe {
    var sb = StrBuf.new();
    ref sb.writeBytes(b.data(), b.len());
    ref sb.take()
}

fn main() {
    // 1. str.find("", -5) == 0, str.replace, StrBuf.writeRepeat
    let fempty = "".find("", -5);
    let rnone = "abc".replace("z", "q");
    let rmulti = "banana".replace("na", "X");
    var sb = StrBuf.new();
    ref sb.writeRepeat(u8(65), 4);
    print("str: {fempty ?? -99} {rnone} {rmulti} {ref sb.take()}");

    // 2. Semaphore multi-permit FIFO wakeup without lost permits
    let sem = sync.Semaphore.new(3);
    sem.acquire(3);
    let log = Chan<int>.new(4);
    let t1 = spawn holdMulti(sem.clone(), 3, log.clone(), 1);
    sleep(10.ms);
    let t2 = spawn holdMulti(sem.clone(), 1, log.clone(), 2);
    sleep(10.ms);
    // Releasing 1 is not enough for head t1 (needs 3); releasing 2 more wakes t1, then t2.
    sem.release(1);
    sleep(5.ms);
    sem.release(2);
    await t1;
    await t2;
    log.close();
    var order = List<int>();
    for id in log { ref order.push(id); }
    print("sem: {order} avail={sem.available()}");

    // 3. stream.merge with empty + fast streams
    let empty = Chan<int>.new(2);
    empty.close();
    let fast = Chan<int>.new(4);
    fast.send(10);
    fast.send(20);
    fast.send(30);
    fast.close();
    var mvals = List<int>();
    for v in stream.merge<Chan<int>, int>([empty, fast], 4) { ref mvals.push(v); }
    ref mvals.sort();
    print("merge: {mvals}");

    // 4. ChunkReader multi-chunk read / readExact / readLine
    let parts = Chan<List<u8>>.new(8);
    parts.send("hel".bytes());
    parts.send("lo\r".bytes());
    parts.send("\nworld\nAB".bytes());
    parts.send("CDE".bytes());
    parts.close();
    var cr = stream.chunkReader(parts);
    let l1 = ref cr.readLine();
    let r1 = ref cr.read(3);
    let l2 = ref cr.readLine();
    let ex1 = ref cr.readExact(4);
    let ex2 = ref cr.readExact(5);
    print("cr: [{l1 ?? "-"}] [{strFromBytes(r1)}] [{l2 ?? "-"}] [{ex1 == null ? "-" : strFromBytes(ex1)}] [{ex2 == null}]");

    // 5. LengthCodec prefix validation & max-frame rejection over TCP loopback
    let l = net.tcpListen("127.0.0.1:0").expect("listen");
    let srv = spawn acceptOne(l.clone());
    let s = (await net.tcpConnect("127.0.0.1:{l.port()}")).expect("connect");
    let badPrefix = stream.LengthCodec { prefixBytes: 3 };
    let bigFrame = "A".repeat(300).bytes();
    let smallCodec = stream.LengthCodec { prefixBytes: 1, maxFrame: 512 };
    let rBadPref = await badPrefix.write(s.clone(), "ok".bytes());
    let rTooBig = await smallCodec.write(s.clone(), bigFrame);
    print("codec: badPrefix={rBadPref.isErr()} tooBig={rTooBig.isErr()}");
    s.close();
    l.close();
    await srv;

    // 6. regex expand safety with empty / missing group
    let re = regex.compile(r"(a)").unwrap();
    print("regex: {re.replaceAll("ab", "$0-$\{\}-$")}");

    // 7. Collections clone / clear / BitSet.last / SortedMap.countRange
    var mp = Map<str, int>();
    ref mp.set("k", 7);
    let mp2 = mp.clone();
    ref mp.clear();
    var s1 = collections.Set<int>.fromList([1, 2, 3, 4]);
    let s2 = collections.Set<int>.fromList([3, 4, 5]);
    let inter = s1.intersect(s2);
    var bs = collections.BitSet();
    ref bs.add(5);
    ref bs.add(70);
    var sm = collections.SortedMap<int, int>();
    ref sm.set(1, 10);
    ref sm.set(5, 50);
    ref sm.set(9, 90);
    print("colls: {mp.len()} {mp2.get("k") ?? 0} {inter.len() == 2 && inter.has(3) && inter.has(4)} {s1.isDisjoint(collections.Set<int>.fromList([9]))} {bs.last() ?? -1} {sm.countRange(2, 6)} {sm.keys()} {sm.values()}");
}
