// std.os.windows: UTF-16, errors, the registry (under a throwaway
// HKEY_CURRENT_USER key it removes), job objects, other processes and the
// process list, machine figures, network adapters and the Wintun loader.
// The program runs itself (args[0]) as the child it puts in jobs, so it
// needs no other tools. Values that differ between machines are checked,
// not printed.

import std.os;
import std.os.process;
import std.os.windows;

fn check(str what, bool ok) { print("{what}: {ok ? "ok" : "FAILED"}"); }

fn main() {
    let a = os.args();
    if a.len() >= 2 && a[1] == "--sleep" {
        sleep(60.s);
        return;
    }

    // ---- UTF-16
    let w = windows.wide("C:\\Temp\\héllo 😀");
    check("wide", w.len() == 17 && w[16] == 0 && w[14] == 55357 && w[15] == 56832);
    check("fromUtf16", windows.fromUtf16(windows.toUtf16("Grüße, 世界 𝄞")) == "Grüße, 世界 𝄞");

    // ---- errors
    let e = windows.winErr("Test", windows.ERROR_ACCESS_DENIED);
    check("errorMessage", e.message().len() > 0 && !e.message().endsWith("\n") && e.isAccessDenied());
    check("unknown code", windows.errorMessage(1999999999) == "error 1999999999");

    // ---- registry
    let path = "Software\\BismuthTest-{os.pid()}";
    let k = windows.createKey(.CurrentUser, path).expect("createKey");
    check("key path", k.path() == "HKEY_CURRENT_USER\\{path}");
    k.setStr("Name", "phosphorus ü").expect("setStr");
    k.setExpandStr("Home", "%USERPROFILE%\\phos").expect("setExpandStr");
    k.setDword("Port", 7777).expect("setDword");
    k.setQword("Big", u64(9000000000)).expect("setQword");
    k.setBinary("Blob", [0, 1, 2, 255]).expect("setBinary");
    k.setMultiStr("Peers", ["alpha", "béta", "gamma"]).expect("setMultiStr");
    k.setMultiStr("None", []).expect("setMultiStr empty");
    k.setStr("", "default").expect("default value");
    check("getStr", k.getStr("Name").or("") == "phosphorus ü");
    check("getStr expand", k.getStr("Home").or("") == "%USERPROFILE%\\phos");
    check("getDword", k.getDword("Port").or(0) == 7777);
    check("getQword", k.getQword("Big").or(0) == u64(9000000000));
    print("getBinary {k.getBinary("Blob")}");
    print("getMultiStr {k.getMultiStr("Peers")}");
    check("getMultiStr empty", k.getMultiStr("None").or(["x"]).len() == 0);
    check("default value", k.getStr("").or("") == "default");
    match k.get("Port") {
        Ok(v) => check("get Dword", v == windows.Value.Dword(7777)),
        Err(x) => check("get Dword", false),
    }
    match k.getDword("Name") {
        Ok(_) => check("type mismatch", false),
        Err(x) => check("type mismatch", x.code == 1629),
    }
    match k.getStr("Missing") {
        Ok(_) => check("missing value", false),
        Err(x) => check("missing value", x.isNotFound()),
    }
    check("has", k.has("Port") && !k.has("Missing"));
    check("setMultiStr refuses empty strings", k.setMultiStr("Bad", ["a", ""]).isErr());
    k.set("Generic", windows.Value.Qword(u64(5))).expect("set");
    check("set Value", k.getQword("Generic").or(0) == u64(5));
    let sub = k.create("Sub\\Deeper").expect("create sub");
    sub.setDword("x", 1).expect("setDword sub");
    sub.close();
    k.create("Other").expect("create other").close();
    var names = k.values().expect("values");
    ref names.sort();
    print("values: {names}");
    var subs = k.subkeys().expect("subkeys");
    ref subs.sort();
    print("subkeys: {subs}");
    let ro = windows.openKey(.CurrentUser, "{path}\\Sub\\Deeper").expect("openKey");
    check("openKey", ro.getDword("x").or(0) == 1);
    check("read-only key refuses writes", ro.setDword("y", 2).isErr());
    ro.close();
    k.deleteValue("Generic").expect("deleteValue");
    check("deleteValue", !k.has("Generic"));
    check("deleteSubKey refuses a key with subkeys", k.deleteSubKey("Sub").isErr());
    k.deleteSubKey("Other").expect("deleteSubKey");
    k.close();
    windows.deleteTree(.CurrentUser, path).expect("deleteTree");
    check("deleteTree", !windows.keyExists(.CurrentUser, path));
    match windows.openKey(.CurrentUser, path) {
        Ok(_) => check("openKey missing", false),
        Err(x) => check("openKey missing", x.isNotFound()),
    }
    check("HKLM readable", windows.openKey(.LocalMachine, "SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion").expect("HKLM").getStr("ProductName").or("").len() > 0);

    // ---- processes
    let me = windows.currentPid();
    check("currentPid", me == os.pid());
    let mine = windows.openProcess(me).expect("openProcess self");
    check("path", mine.path().or("").toLower().endsWith(".exe"));
    check("running", mine.isRunning() && mine.exitCode().or(0) == null);
    mine.close();
    let child = process.start([a[0], "--sleep"]).expect("start child");
    let p = windows.openProcess(child.pid()).expect("openProcess child");
    let list = windows.listProcesses().expect("listProcesses");
    check("listProcesses self", list.any(x => x.pid == me && x.exe.toLower().endsWith(".exe")));
    check("listProcesses child", list.any(x => x.pid == child.pid() && x.parentPid == me));
    p.terminate(3).expect("terminate");
    check("wait", p.wait(10000).or(false));
    check("exit code", (p.exitCode().or(null) ?? -1) == 3 && !p.isRunning());
    check("terminate an ended process", p.terminate(4).isOk());
    p.close();
    child.wait().expect("wait child");
    match windows.openProcess(2147483644) {
        Ok(_) => check("openProcess missing", false),
        Err(x) => check("openProcess missing", x.code == windows.ERROR_INVALID_PARAMETER),
    }

    // ---- jobs
    let job = windows.createJob().expect("createJob");
    job.setLimits({ killOnClose: true, dieOnException: true }).expect("setLimits");
    let c1 = process.start([a[0], "--sleep"]).expect("start");
    job.assignPid(c1.pid()).expect("assignPid");
    check("activeProcesses", job.activeProcesses().or(0) == 1);
    job.terminate(7).expect("terminate job");
    check("job exit code", (c1.wait().expect("wait").code ?? -1) == 7);
    check("activeProcesses after", job.activeProcesses().or(-1) == 0);
    let c2 = process.start([a[0], "--sleep"]).expect("start");
    job.assignPid(c2.pid()).expect("assignPid");
    let p2 = windows.openProcess(c2.pid()).expect("openProcess");
    job.close();
    check("kill on close", p2.wait(10000).or(false));
    p2.close();
    c2.wait().expect("wait");

    // ---- machine
    let m = windows.memoryStatus().expect("memoryStatus");
    check("memoryStatus", m.totalPhys > 0 && m.availPhys <= m.totalPhys && m.load >= 0 && m.load <= 100 && m.totalVirtual > 0);
    let d = windows.diskSpace("{os.env("SystemDrive") ?? "C:"}\\").expect("diskSpace");
    check("diskSpace", d.total > 0 && d.free <= d.total && d.available <= d.total);
    check("diskSpace missing", windows.diskSpace("Q:\\no\\such\\dir").isErr());
    let t0 = windows.cpuTimes().expect("cpuTimes");
    var x = 0;
    for i in 0..20000000 { x = (x * 31 + i) % 1000003; }
    let t1 = windows.cpuTimes().expect("cpuTimes");
    let u = windows.cpuUsage(t0, t1);
    check("cpuTimes", t1.kernel >= t0.kernel && t1.user >= t0.user && t1.idle >= t0.idle && u >= 0.0 && u <= 1.0 && x >= 0);
    check("uptimeMs", windows.uptimeMs() > 0);

    // ---- adapters
    let ads = windows.adapters().expect("adapters");
    check("adapters", ads.len() > 0);
    check("adapter fields", ads.all(ad => ad.name.startsWith("\{") && (ad.mac.isEmpty() || ad.mac.len() == ad.macBytes.len() * 3 - 1)));
    check("loopback", ads.any(ad => ad.addresses.any(ip => ip.ip == "127.0.0.1" && ip.prefix == 8 && !ip.v6) || ad.addresses.any(ip => ip.ip == "::1" && ip.v6)));

    // ---- Wintun: GUIDs, and the loader without the DLL
    print("{windows.parseGuid("\{6B2F1A52-0B5D-4C33-9E37-2D1C4B9F7A10}").or([])}");
    check("bad GUID", windows.parseGuid("6b2f1a52-0b5d-4c33-9e37").isErr());
    match windows.loadWintun("bismuth-no-such-wintun.dll") {
        Ok(_) => check("loadWintun missing", false),
        Err(x) => check("loadWintun missing", x.code == windows.ERROR_MOD_NOT_FOUND),
    }
}
