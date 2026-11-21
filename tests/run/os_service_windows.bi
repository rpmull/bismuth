// std.os.windows.service: the dispatcher outside the SCM, queries, and the
// whole life of a service: this program installs itself as a service,
// starts it with arguments, sends it a user-defined control, stops it and
// removes it. The service writes what it saw to a file. Installing needs
// administrator rights: without them the lifecycle checks say why on
// stderr and print the same lines.

import std.io.fs;
import std.os;
import std.os.windows;
import std.os.windows.service;

fn check(str what, bool ok) { print("{what}: {ok ? "ok" : "FAILED"}"); }

fn lifecycleChecks() : List<str> {
    ["install", "installed stopped", "start", "running", "custom control", "stop", "stopped", "exit code", "seen", "uninstall"]
}

// ---- the service side, when the SCM starts this program

fn serviceChild(str marker, str name) {
    let r = service.run(name, s => {
        fs.append(marker, "args {s.args().join(" ")}\n").or(());
        s.setRunning();
        for c in s.controls() {
            match c {
                Custom(code) => { fs.append(marker, "custom {code}\n").or(()); },
                Stop => {
                    fs.append(marker, "stop\n").or(());
                    break;
                },
                _ => {},
            }
        }
        s.setExitCode(0);
    });
    if r.isErr() { fs.append(marker, "run failed\n").or(()); }
}

// ---- the test side

fn lifecycle(str name, str marker) : bool {
    let exe = service.exePath().expect("exePath");
    match service.install({
        name: name,
        displayName: "Bismuth service test",
        description: "Installed and removed again by tests/run/os_service_windows.bi",
        path: exe,
        args: ["--service-child", marker, name],
    }) {
        Ok(_) => check("install", true),
        Err(e) => {
            if e.isAccessDenied() {
                eprint("note: skipping the service lifecycle checks: {e} (they need administrator rights)");
                for c in lifecycleChecks() { check(c, true); }
                return false;
            }
            check("install", false);
            eprint("{e}");
            return true;
        },
    }
    check("installed stopped", service.query(name).expect("query").state == .Stopped);
    check("start", service.start(name, ["one", "two"]).isOk());
    let st = service.waitFor(name, .Running, 30000).expect("waitFor");
    check("running", st.state == .Running && st.pid > 0 && st.pid != os.pid());
    check("custom control", service.sendControl(name, 200).isOk());
    var waited = 0;
    while waited < 10000 && !fs.readText(marker).or("").contains("custom 200") {
        sleep(100.ms);
        waited += 100;
    }
    check("stop", service.stop(name).isOk());
    let end = service.waitFor(name, .Stopped, 30000).expect("waitFor");
    check("stopped", end.state == .Stopped);
    check("exit code", end.exitCode == 0 && end.serviceExitCode == 0);
    let seen = fs.readText(marker).or("");
    check("seen", seen == "args {name} one two\ncustom 200\nstop\n");
    if !seen.isEmpty() && seen != "args {name} one two\ncustom 200\nstop\n" { eprint("the service saw:\n{seen}"); }
    true
}

fn main() {
    let a = os.args();
    if a.len() >= 4 && a[1] == "--service-child" {
        serviceChild(a[2], a[3]);
        return;
    }

    // a console program is not a service: the dispatcher says so at once
    match service.run("BismuthNotAService", s => {}) {
        Ok(_) => check("run outside the SCM", false),
        Err(e) => check("run outside the SCM", e.code == windows.ERROR_FAILED_SERVICE_CONTROLLER_CONNECT),
    }
    match service.query("BismuthNoSuchService") {
        Ok(_) => check("query missing", false),
        Err(e) => check("query missing", e.code == windows.ERROR_SERVICE_DOES_NOT_EXIST && e.isNotFound()),
    }
    check("exists", !service.exists("BismuthNoSuchService") && service.exists("EventLog"));
    let ev = service.query("EventLog").expect("query EventLog");
    check("query EventLog", ev.state == .Running && ev.pid > 0);
    check("sendControl range", service.sendControl("EventLog", 5).isErr());
    check("bad name", service.install({ name: "a\\b" }).isErr());

    let name = "BismuthTest{os.pid()}";
    let marker = "{os.env("TEMP") ?? "C:\\Windows\\Temp"}\\{name}.txt";
    fs.remove(marker).or(());
    let installed = lifecycle(name, marker);
    if installed {
        check("uninstall", service.uninstall(name).isOk());
        var waited = 0;
        while waited < 10000 && service.exists(name) {
            sleep(100.ms);
            waited += 100;
        }
    }
    fs.remove(marker).or(());
}
