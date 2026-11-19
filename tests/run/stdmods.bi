import std.io.fs;
import std.os;
import std.time;
import std.rand;

fn main() : void ! fs.IoError {
    let path = "bismuth_test_file.txt";
    fs.write(path, "line one\nline two\n")?;
    fs.append(path, "line three\n")?;
    let text = fs.readText(path)?;
    let lines = text.lines();
    print("lines {lines.len}: {lines}");
    let bytes = fs.read(path)?;
    print("bytes {bytes.len} first {bytes[0]}");
    print("exists {fs.exists(path)} missing {fs.exists("/nope/x")}");
    match fs.readText("/nope/x") {
        Ok(t) => print("??"),
        Err(e) => print("error {e}"),
    }
    fs.remove(path)?;
    print("args {os.args().len > 0}");
    print("path set {os.env("PATH") != null}");
    var r = rand.Rng.new(42);
    let a = ref r.range(1, 6);
    print("dice in range {a >= 1 && a <= 6}");
    let t0 = time.now();
    print("elapsed small {t0.elapsed() < 1.s}");
    let names = fs.listDir(".")?;
    print("listed {names.contains("stdmods.bi")} {names.contains(".")}");
    print("missing dir {fs.listDir("nope_dir").isErr()}");
    print("pid {os.pid() > 0} host {os.hostname().len > 0} cpus {os.cpuCount() > 0}");
    print("wall clock {time.unixMillis() > 1700000000000}");
    let t1 = time.now();
    time.sleep(20.ms);
    let slept = t1.elapsed();
    print("slept {slept >= 15.ms && slept < 2.s}");
}
