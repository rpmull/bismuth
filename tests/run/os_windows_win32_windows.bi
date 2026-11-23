// std.os.windows' tokens, SIDs, sessions, processes started through an
// attribute list, jobs, the registry's RegGetValueW and RegOpenCurrentUser,
// desktops, input, DPI, display configuration, SetupAPI, known folders, the
// recycle bin, OS threads, MMCSS, power throttling and SRW locks. Values
// that differ between machines are checked, not printed. The program runs
// itself (args[0]) as the child it starts.

import std.os;
import std.os.process;
import std.os.windows;
import std.interop.com;
import std.io.fs;

fn check(str what, bool ok) { print("{what}: {ok ? "ok" : "FAILED"}"); }

struct Probe {
    Atomic<int> ran;
    Atomic<int> impersonated;
    Atomic<int> mmcss;
}

fn onThread(Probe p) {
    p.ran.add(1);
    // impersonation and MMCSS belong to this OS thread
    match windows.processToken(windows.TOKEN_DUPLICATE | windows.TOKEN_QUERY) {
        Ok(t) => {
            match t.duplicate(false) {
                Ok(d) => {
                    if d.impersonate().isOk() {
                        let tt = windows.threadToken().or(null);
                        if tt != null {
                            p.impersonated.add(1);
                            unsafe { tt.close(); }
                        }
                        windows.revertToSelf().expect("revertToSelf");
                    }
                    unsafe { d.close(); }
                },
                Err(e) => {},
            }
            unsafe { t.close(); }
        },
        Err(e) => {},
    }
    match windows.mmcss("Games") {
        Ok(m) => {
            if m.setPriority(.High).isOk() { p.mmcss.add(1); }
            unsafe { m.revert(); }
        },
        Err(e) => {},
    }
}

fn main() {
    let a = os.args();
    if a.len() >= 3 && a[1] == "--exit" {
        os.exit(a[2].parseInt().or(1));
    }

    // ---- SIDs
    let sys = windows.parseSid("S-1-5-18").expect("parseSid");
    print("sid {sys} {sys.bytes():hex} rid {sys.rid()}");
    check("well-known", sys.isWellKnown(windows.WIN_LOCAL_SYSTEM_SID) && !sys.isWellKnown(windows.WIN_WORLD_SID));
    check("account", sys.account().or(windows.Account { domain: "", name: "", kind: 0 }).name == "SYSTEM");
    let long = windows.parseSid("S-1-5-21-3623811015-3361044348-30300820-1013").expect("parseSid");
    print("sid {long} rid {long.rid()} authority {long.authority()} parts {long.subauthorities().len()}");
    check("sid round trip", windows.Sid.fromBytes(long.bytes()).expect("fromBytes").str() == long.str());
    check("bad sids", windows.parseSid("S-2-5-18").isErr() && windows.parseSid("S-1").isErr() && windows.parseSid("X-1-5-18").isErr() && windows.parseSid("S-1-5-x").isErr());

    // ---- tokens and sessions
    let me = windows.currentPid();
    let tok = windows.processToken().expect("processToken");
    let user = tok.user().expect("user");
    check("token user", user.str().startsWith("S-1-5-"));
    check("token session", tok.sessionId().or(-1) == windows.processSession(me).or(-2));
    check("token elevation", tok.isElevated().isOk());
    check("integrity level", tok.integrityLevel().or(0) >= 8192);
    check("not impersonating", windows.threadToken().or(null) == null);
    check("profile dir", tok.profileDir().or("").len() > 2);
    check("environment", tok.environment().or([]).any(e => e.toUpper().startsWith("SYSTEMROOT=")));
    unsafe { tok.close(); }
    check("enable a privilege", windows.enablePrivilege(windows.SE_SHUTDOWN_NAME).isOk());
    check("console session", windows.activeConsoleSession() >= -1);
    let sessions = windows.sessions().expect("sessions");
    let mine = windows.processSession(me).or(-1);
    check("sessions", sessions.any(s => s.id == mine));
    check("session user", windows.sessionUser(mine).isOk());

    // ---- an OS thread of its own: impersonation, MMCSS
    let probe = Probe { ran: Atomic<int>(0), impersonated: Atomic<int>(0), mmcss: Atomic<int>(0) };
    let t = windows.thread(probe, onThread).expect("thread");
    check("thread joined", t.join(30000));
    check("thread ran", probe.ran.load() == 1);
    check("impersonated there", probe.impersonated.load() == 1);
    check("mmcss there", probe.mmcss.load() == 1);

    // ---- SRW locks
    let l = windows.SrwLock.new();
    let l2 = l;
    l.lock();
    check("srw exclusive", !l2.tryLock() && !l2.tryLockShared());
    l.unlock();
    l.lockShared();
    check("srw shared", l2.tryLockShared() && !l2.tryLock());
    l2.unlockShared();
    l.unlockShared();
    var n = 0;
    l.with(() => { n += 1; });
    check("srw with", n == 1 && l.tryLock());
    l.unlock();

    // ---- power throttling
    check("process power throttling", windows.setProcessPowerThrottling(.Off).isOk() && windows.setProcessPowerThrottling(.Auto).isOk());
    check("thread power throttling", windows.setThreadPowerThrottling(.Auto).isOk());

    // ---- a process started suspended, in a job from the start
    let job = windows.createJob().expect("createJob");
    job.setLimits({ killOnClose: true, breakawayOk: true }).expect("setLimits");
    check("empty job", job.processIds().or([0]).isEmpty());
    let cmd = process.commandLine([a[0], "--exit", "7"]);
    let st = windows.startProcess(cmd, { flags: windows.CREATE_SUSPENDED | windows.CREATE_NO_WINDOW, jobs: [job.handle()] }).expect("startProcess");
    check("suspended thread", st.thread != 0 && st.tid > 0);
    check("job pids", job.processIds().or([]).contains(st.process.pid()));
    check("in the job", job.contains(st.process).or(false) && windows.inAnyJob(st.process).or(false));
    windows.resumeThread(st.thread).expect("resumeThread");
    check("child exit", st.process.wait(30000).or(false) && (st.process.exitCode().or(null) ?? -1) == 7);
    st.process.close();
    let plain = windows.startProcess(cmd, { flags: windows.CREATE_NO_WINDOW, env: ["A=1"], cwd: os.env("SystemRoot") ?? "C:\\Windows" }).expect("startProcess env");
    check("plain child", plain.thread == 0 && plain.process.wait(30000).or(false) && (plain.process.exitCode().or(null) ?? -1) == 7);
    plain.process.close();
    job.close();

    // ---- registry
    let cu = windows.openCurrentUser().expect("openCurrentUser");
    check("openCurrentUser", cu.subkeys().or([]).len() > 0);
    cu.close();
    let product = windows.getValue(.LocalMachine, "SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion", "ProductName").expect("getValue");
    check("getValue", match product { Str(s) => s.startsWith("Windows"), _ => false });
    let path = "Software\\BismuthWin32Test-{os.pid()}";
    let k = windows.createKey(.CurrentUser, path).expect("createKey");
    k.setExpandStr("Dir", "%SystemRoot%\\x").expect("setExpandStr");
    k.close();
    let raw = windows.getValue(.CurrentUser, path, "Dir").expect("getValue raw");
    let expanded = windows.getValue(.CurrentUser, path, "Dir", true).expect("getValue expanded");
    check("getValue unexpanded", raw == windows.Value.ExpandStr("%SystemRoot%\\x"));
    check("getValue expanded", match expanded { Str(s) => !s.contains("%") && s.toLower().endsWith("\\x"), _ => false });
    match windows.getValue(.CurrentUser, path, "Missing") {
        Ok(_) => check("getValue missing", false),
        Err(e) => check("getValue missing", e.isNotFound()),
    }
    windows.deleteTree(.CurrentUser, path).expect("deleteTree");

    // ---- desktops, input, windows, DPI
    let desk = windows.threadDesktop().expect("threadDesktop");
    check("desktop name", desk.name().or("").len() > 0);
    check("sendInput nothing", windows.sendInput([]).or(-1) == 0);
    check("placement of no window", windows.windowPlacement(0).isErr());
    check("system dpi", windows.dpiForSystem() >= 96);
    let prev = windows.setThreadDpiAwareness(.PerMonitorV2);
    check("thread dpi awareness", prev != 0);
    windows.restoreThreadDpiAwareness(prev);
    check("input events", windows.mouseMove(1, 2) == windows.Input.Mouse(1, 2, 0, windows.MOUSEEVENTF_MOVE) && windows.keyEvent(65, false) == windows.Input.Key(65, 0, windows.KEYEVENTF_KEYUP));

    // ---- display configuration (none in a session without a display)
    match windows.queryDisplayConfig() {
        Ok(cfg) => {
            var ok = true;
            for p in cfg.paths {
                if !p.isActive() { ok = false; }
                let name = windows.sourceName(p.sourceAdapter, p.sourceId).or("");
                if !name.startsWith("\\\\.\\DISPLAY") { ok = false; }
                if windows.targetName(p.targetAdapter, p.targetId).isErr() { ok = false; }
                let i = int(p.sourceModeIdx);
                if i < cfg.modes.len() && (!cfg.modes[i].isSource() || cfg.modes[i].source().width <= 0) { ok = false; }
            }
            check("display config", ok);
        },
        Err(e) => check("display config", e.code == windows.ERROR_ACCESS_DENIED || e.code == windows.ERROR_NOT_SUPPORTED),
    }

    // ---- SetupAPI: disks (GUID_DEVINTERFACE_DISK)
    let disks = windows.deviceInterfaces(com.parseGuid("53f56307-b6bf-11d0-94f2-00a0c91efb8b").expect("guid")).expect("deviceInterfaces");
    check("disk interfaces", disks.len() > 0 && disks.all(d => d.path.startsWith("\\\\?\\")));

    // ---- known folders and the recycle bin
    check("LocalAppData", windows.knownFolder(.LocalAppData).or("").toLower().endsWith("\\appdata\\local"));
    check("Windows folder", windows.knownFolder(.Windows).or("").toLower() == (os.env("SystemRoot") ?? "").toLower());
    check("ProgramData", windows.knownFolderById(windows.KnownFolder.ProgramData.guid()).or("").len() > 3);
    check("recycle bin", windows.recycleBin().isOk());
    let tmp = "{os.env("TEMP") ?? "C:\\Windows\\Temp"}\\bismuth-recycle-{os.pid()}.txt";
    fs.write(tmp, "bin me").expect("write");
    windows.recycle([tmp]).expect("recycle");
    check("recycled", !fs.exists(tmp));
    print("done");
}
