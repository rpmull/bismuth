// service: running as a Windows service, and installing, starting,
// stopping and querying services through the Service Control Manager
// (advapi32).
//
//   fn main() {
//       match service.run("phosphorus", serve) {
//           Ok(_) => {},
//           Err(e) => {
//               // not started by the SCM: run in the console instead
//               if e.code != windows.ERROR_FAILED_SERVICE_CONTROLLER_CONNECT { panic("{e}"); }
//               runInConsole();
//           },
//       }
//   }
//
//   fn serve(service.Service s) {
//       startServer();
//       s.setRunning();
//       for c in s.controls() {                 // Stop, Shutdown, ...
//           if c == .Stop || c == .Shutdown { break; }
//       }
//       stopServer();                           // STOP_PENDING is already reported
//   }                                           // returning reports STOPPED
//
// run hands the main thread to the SCM's dispatcher (StartServiceCtrlDispatcherW).
// The SCM calls back on its own threads, through `export c fn`s: the
// service function runs on the thread the SCM starts for it, and controls
// arrive on the main thread, which queues them on a channel. One service
// per process (SERVICE_WIN32_OWN_PROCESS).

import std.os.process;
import std.os.windows;

@link("advapi32") extern c fn StartServiceCtrlDispatcherW(*u8 table) : i32;
@link("advapi32") extern c fn RegisterServiceCtrlHandlerExW(*u16 name, *u8 handler, *u8 context) : int;
@link("advapi32") extern c fn SetServiceStatus(int handle, *u32 status) : i32;
@link("advapi32") extern c fn OpenSCManagerW(*u16 machine, *u16 db, u32 access) : int;
@link("advapi32") extern c fn CreateServiceW(int scm, *u16 name, *u16 display, u32 access, u32 kind, u32 start, u32 errorControl,
    *u16 path, *u16 group, *u32 tag, *u16 deps, *u16 account, *u16 password) : int;
@link("advapi32") extern c fn OpenServiceW(int scm, *u16 name, u32 access) : int;
@link("advapi32") extern c fn DeleteService(int svc) : i32;
@link("advapi32") extern c fn StartServiceW(int svc, u32 argc, **u16 argv) : i32;
@link("advapi32") extern c fn ControlService(int svc, u32 control, *u32 status) : i32;
@link("advapi32") extern c fn QueryServiceStatusEx(int svc, i32 level, *u8 buf, u32 size, *u32 needed) : i32;
@link("advapi32") extern c fn ChangeServiceConfig2W(int svc, u32 level, *u8 info) : i32;
@link("advapi32") extern c fn CloseServiceHandle(int h) : i32;
@link("kernel32") extern c fn GetModuleFileNameW(*u8 module, *u16 buf, u32 size) : u32;
@link("kernel32") extern c fn GetLastError() : u32;
@link("kernel32") extern c fn Sleep(u32 ms);

const SERVICE_WIN32_OWN_PROCESS = 16;

// SERVICE_CONTROL_* codes
const CONTROL_STOP = 1;
const CONTROL_PAUSE = 2;
const CONTROL_CONTINUE = 3;
const CONTROL_INTERROGATE = 4;
const CONTROL_SHUTDOWN = 5;
const CONTROL_PARAMCHANGE = 6;
const CONTROL_DEVICEEVENT = 11;
const CONTROL_POWEREVENT = 13;
const CONTROL_SESSIONCHANGE = 14;
const CONTROL_PRESHUTDOWN = 15;
const CONTROL_TIMECHANGE = 16;

// SERVICE_ACCEPT_* bits
const ACCEPT_STOP = 1;
const ACCEPT_PAUSE_CONTINUE = 2;
const ACCEPT_SHUTDOWN = 4;
const ACCEPT_PARAMCHANGE = 8;
const ACCEPT_POWEREVENT = 64;
const ACCEPT_SESSIONCHANGE = 128;
const ACCEPT_PRESHUTDOWN = 256;

// access rights
const SC_MANAGER_CONNECT = 1;
const SC_MANAGER_CREATE_SERVICE = 2;
const SERVICE_QUERY_STATUS = 4;
const SERVICE_START = 16;
const SERVICE_STOP = 32;
const SERVICE_PAUSE_CONTINUE = 64;
const SERVICE_USER_DEFINED_CONTROL = 256;
const SERVICE_ALL_ACCESS = 983551;
const DELETE_ACCESS = 65536;

// State is a service's status as the SCM knows it.
enum State {
    Stopped,            // 1
    StartPending,       // 2
    StopPending,        // 3
    Running,            // 4
    ContinuePending,    // 5
    PausePending,       // 6
    Paused,             // 7
}

fn stateCode(State s) : int {
    match s {
        Stopped => 1,
        StartPending => 2,
        StopPending => 3,
        Running => 4,
        ContinuePending => 5,
        PausePending => 6,
        Paused => 7,
    }
}

fn stateOf(int code) : State {
    match code {
        2 => State.StartPending,
        3 => State.StopPending,
        4 => State.Running,
        5 => State.ContinuePending,
        6 => State.PausePending,
        7 => State.Paused,
        _ => State.Stopped,
    }
}

// Control is a request the SCM delivers to a running service.
enum Control {
    Stop,                       // net stop, sc stop, the Services console
    Shutdown,                   // the system is shutting down (about 20 s to stop)
    Preshutdown,                // before Shutdown, with the time preshutdown allows
    Pause,                      // PAUSE_PENDING is reported; call setPaused
    Continue,                   // CONTINUE_PENDING is reported; call setRunning
    ParamChange,                // the service's parameters changed
    SessionChange(int event),   // a user session changed (WTS_* event)
    PowerEvent(int event),      // PBT_* power event
    Custom(int code),           // a user-defined control, 128 to 255 (sendControl)
    Other(int code, int event),
}

// RunOptions: the controls the service accepts, and how long it may take
// to start and stop.
struct RunOptions {
    bool acceptStop          = true;
    bool acceptShutdown      = true;
    bool acceptPreshutdown   = false;
    bool acceptPauseContinue = false;
    bool acceptParamChange   = false;
    bool acceptSessionChange = false;
    bool acceptPowerEvent    = false;
    int  startWaitHint       = 30000;   // ms the SCM waits for each start checkpoint
    int  stopWaitHint        = 30000;   // ms it waits for each stop checkpoint
    // report STOP_PENDING as soon as Stop, Shutdown or Preshutdown arrives;
    // false leaves the service RUNNING (as windows-service programs do)
    // until it calls setStopPending or returns
    bool reportStopPending   = true;
}

// SvcState is the one service this process runs: the SCM's callbacks have
// no context argument of ours, so it lives in static memory.
struct SvcState {
    bool          started;
    List<u16>     wname;
    str           name;
    List<str>     args;
    Chan<Control> ch;
    fn(Service)   main;
    RunOptions    opts;
    int           handle;
    int           state;
    int           checkpoint;
    int           exitCode;
    int           specificExitCode;
    int           failed;   // a WinError code from the service thread, 0 for none
}

fn svcState() : *SvcState unsafe { core.static<SvcState>("os.windows.service") }

// Service is the running service, given to the function run calls.
struct Service {
    priv *SvcState st;
}

// run runs this program as service name: it returns when the service has
// stopped. main is called on a thread the SCM starts, with START_PENDING
// reported; it reports RUNNING with setRunning, reads controls from
// controls(), and STOPPED is reported when it returns. A program the SCM
// did not start gets ERROR_FAILED_SERVICE_CONTROLLER_CONNECT at once.
fn run(str name, fn(Service) main, RunOptions opts = {}) : void ! windows.WinError unsafe {
    let st = svcState();
    if st[0].started { return windows.winErr("service.run: a service is already running in this process", windows.ERROR_SERVICE_ALREADY_RUNNING); }
    mem.write(st, 0, SvcState {
        started: true, wname: windows.wide(name), name: name, args: [], ch: Chan<Control>.new(64), main: main, opts: opts,
        handle: 0, state: 2, checkpoint: 0, exitCode: 0, specificExitCode: 0, failed: 0,
    });
    // the SCM's threads run Bismuth code from here on
    core.markThreaded();
    // SERVICE_TABLE_ENTRYW: lpServiceName, lpServiceProc; a zeroed entry ends it
    var [4]int table;
    table[0] = core.bitcast<int>(st[0].wname.asSlice().data());
    table[1] = core.bitcast<int>(core.fnAddr(bicServiceMain));
    table[2] = 0;
    table[3] = 0;
    if StartServiceCtrlDispatcherW(mem.cast<u8>(mem.addr(table))) == 0 {
        st[0].started = false;
        return windows.lastError("StartServiceCtrlDispatcherW");
    }
    st[0].started = false;
    if st[0].failed != 0 { return windows.winErr("RegisterServiceCtrlHandlerExW {name}", st[0].failed); }
}

// bicServiceMain is the ServiceMain the SCM calls on its own thread.
export c fn bicServiceMain(u32 argc, **u16 argv) unsafe {
    let st = svcState();
    var List<str> args = [];
    var i = 0;
    while i < int(argc) {
        ref args.push(windows.fromWideZ(argv[i]));
        i += 1;
    }
    st[0].args = args;
    st[0].handle = RegisterServiceCtrlHandlerExW(st[0].wname.asSlice().data(), core.fnAddr(bicServiceControl), mem.null<u8>());
    if st[0].handle == 0 {
        st[0].failed = int(GetLastError());
        return;
    }
    let s = Service { st: st };
    report(st, 2, st[0].opts.startWaitHint);
    st[0].main(s);
    st[0].ch.close();
    report(st, 1, 0);
}

// bicServiceControl is the HandlerEx the SCM calls, on the main thread,
// for each control: interrogation is answered here, the rest is queued.
export c fn bicServiceControl(u32 control, u32 eventType, *u8 eventData, *u8 context) : u32 unsafe {
    let st = svcState();
    let c = int(control);
    let ev = int(eventType);
    var Control? msg = null;
    if c == CONTROL_INTERROGATE {
        report(st, st[0].state, 0);
        return 0;
    } else if c == CONTROL_STOP || c == CONTROL_SHUTDOWN || c == CONTROL_PRESHUTDOWN {
        if st[0].opts.reportStopPending && st[0].state != 1 && st[0].state != 3 { report(st, 3, st[0].opts.stopWaitHint); }
        msg = c == CONTROL_STOP ? Control.Stop : (c == CONTROL_SHUTDOWN ? Control.Shutdown : Control.Preshutdown);
    } else if c == CONTROL_PAUSE {
        report(st, 6, st[0].opts.stopWaitHint);
        msg = Control.Pause;
    } else if c == CONTROL_CONTINUE {
        report(st, 5, st[0].opts.startWaitHint);
        msg = Control.Continue;
    } else if c == CONTROL_PARAMCHANGE {
        msg = Control.ParamChange;
    } else if c == CONTROL_SESSIONCHANGE {
        msg = Control.SessionChange(ev);
    } else if c == CONTROL_POWEREVENT {
        msg = Control.PowerEvent(ev);
    } else if c >= 128 && c <= 255 {
        msg = Control.Custom(c);
    } else if c == CONTROL_DEVICEEVENT || c == CONTROL_TIMECHANGE {
        msg = Control.Other(c, ev);
    }
    if msg == null { return u32(windows.ERROR_CALL_NOT_IMPLEMENTED); }
    st[0].ch.send(msg);
    0
}

fn acceptedControls(view RunOptions o) : int {
    var a = 0;
    if o.acceptStop { a = a | ACCEPT_STOP; }
    if o.acceptShutdown { a = a | ACCEPT_SHUTDOWN; }
    if o.acceptPreshutdown { a = a | ACCEPT_PRESHUTDOWN; }
    if o.acceptPauseContinue { a = a | ACCEPT_PAUSE_CONTINUE; }
    if o.acceptParamChange { a = a | ACCEPT_PARAMCHANGE; }
    if o.acceptSessionChange { a = a | ACCEPT_SESSIONCHANGE; }
    if o.acceptPowerEvent { a = a | ACCEPT_POWEREVENT; }
    a
}

// report sends SetServiceStatus: pending states count checkpoints up,
// settled ones reset them, and only a running or paused service takes
// controls, so a stop never overtakes a start still in progress.
fn report(*SvcState st, int state, int waitHint) unsafe {
    if st[0].handle == 0 { return; }
    let pending = state == 2 || state == 3 || state == 5 || state == 6;
    if !pending {
        st[0].checkpoint = 0;
    } else if st[0].state == state {
        st[0].checkpoint += 1;
    } else {
        st[0].checkpoint = 1;
    }
    let cp = st[0].checkpoint;
    st[0].state = state;
    let acc = state == 4 || state == 7 ? acceptedControls(st[0].opts) : 0;
    // SERVICE_STATUS: dwServiceType, dwCurrentState, dwControlsAccepted,
    // dwWin32ExitCode, dwServiceSpecificExitCode, dwCheckPoint, dwWaitHint
    var [7]u32 s;
    s[0] = u32(SERVICE_WIN32_OWN_PROCESS);
    s[1] = u32.wrap(state);
    s[2] = u32.wrap(acc);
    // a service-specific code goes with ERROR_SERVICE_SPECIFIC_ERROR (1066)
    s[3] = u32.wrap(st[0].specificExitCode != 0 ? 1066 : st[0].exitCode);
    s[4] = u32.wrap(st[0].specificExitCode);
    s[5] = u32.wrap(cp);
    s[6] = u32.wrap(pending ? waitHint : 0);
    SetServiceStatus(st[0].handle, mem.cast<u32>(mem.addr(s)));
}

impl Service {
    // name is the service's name, as run was given it.
    fn name(view self) : str unsafe { self.st[0].name }

    // args are the start parameters: the service name, then what
    // `sc start name a b` or service.start passed.
    fn args(view self) : List<str> unsafe { self.st[0].args }

    // controls is the channel controls arrive on; it is closed when the
    // service function returns.
    fn controls(view self) : Chan<Control> unsafe { self.st[0].ch.clone() }

    // state is the status last reported.
    fn state(view self) : State unsafe { stateOf(self.st[0].state) }

    // setRunning reports RUNNING: the service has started (or continued).
    fn setRunning(view self) unsafe { report(self.st, 4, 0); }

    fn setPaused(view self) unsafe { report(self.st, 7, 0); }

    // setStartPending reports progress while starting: each call is a
    // checkpoint, and the SCM gives the next one waitHintMs milliseconds.
    fn setStartPending(view self, int waitHintMs) unsafe { report(self.st, 2, waitHintMs); }

    // setStopPending reports progress while stopping.
    fn setStopPending(view self, int waitHintMs) unsafe { report(self.st, 3, waitHintMs); }

    // setExitCode sets the Win32 error code reported with STOPPED (0: a
    // clean stop).
    fn setExitCode(view self, int code) unsafe { self.st[0].exitCode = code; }

    // setServiceExitCode sets a code of the service's own, reported with
    // ERROR_SERVICE_SPECIFIC_ERROR.
    fn setServiceExitCode(view self, int code) unsafe { self.st[0].specificExitCode = code; }
}

// ---------------------------------------------------------------- the SCM

// StartType is when the SCM starts a service.
enum StartType {
    Boot,       // device drivers only
    System,     // device drivers only
    Auto,       // at boot
    Demand,     // when asked (sc start, service.start)
    Disabled,
}

fn startTypeCode(StartType t) : int {
    match t {
        Boot => 0,
        System => 1,
        Auto => 2,
        Demand => 3,
        Disabled => 4,
    }
}

// Config describes a service for install.
struct Config {
    str       name;
    str       displayName       = "";           // the name the Services console shows ("" : name)
    str       description       = "";
    str       path              = "";           // the executable ("" : this program)
    List<str> args              = [];           // arguments on the service's command line
    StartType start             = .Demand;
    bool      delayedAutoStart  = false;        // with .Auto: start a little after boot
    str       account           = "";           // "" : LocalSystem; "NT AUTHORITY\\LocalService", ".\\user"
    str       password          = "";
    List<str> dependencies      = [];           // services that must run first
    bool      restartOnFailure  = false;        // the SCM restarts the service when it dies
    int       restartDelayMs    = 5000;
}

// Status is what QueryServiceStatusEx reports.
struct Status {
    State state;
    int   pid;              // 0 when not running
    int   exitCode;         // the Win32 exit code
    int   serviceExitCode;  // the service-specific one, with exitCode 1066
    int   checkpoint;
    int   waitHint;
    int   controlsAccepted; // ACCEPT_* bits
}

fn wideOrNull(view List<u16> w, view str s) : *u16 unsafe { s.isEmpty() ? mem.null<u16>() : w.asSlice().data() }

// openScm connects to the local Service Control Manager.
fn openScm(int access) : int ! windows.WinError unsafe {
    let h = OpenSCManagerW(mem.null<u16>(), mem.null<u16>(), u32.wrap(access));
    if h == 0 { return windows.lastError("OpenSCManagerW"); }
    h
}

// withService opens service name with access and runs f on its handle.
fn openService(int scm, str name, int access) : int ! windows.WinError unsafe {
    let w = windows.wide(name);
    let h = OpenServiceW(scm, w.asSlice().data(), u32.wrap(access));
    if h == 0 { return windows.lastError("OpenServiceW {name}"); }
    h
}

// exePath is this program's executable.
fn exePath() : str ! windows.WinError unsafe {
    let buf = mem.alloc<u16>(32768);
    defer mem.free(buf);
    let n = int(GetModuleFileNameW(mem.null<u8>(), buf, 32768));
    if n == 0 { return windows.lastError("GetModuleFileNameW"); }
    windows.fromWide(buf, n)
}

// install creates a service (administrator rights needed).
fn install(view Config c) : void ! windows.WinError unsafe {
    if c.name.isEmpty() || c.name.contains("/") || c.name.contains("\\") {
        return windows.winErr("CreateServiceW: bad service name \"{c.name}\"", windows.ERROR_INVALID_PARAMETER);
    }
    let exe = c.path.isEmpty() ? exePath()? : c.path;
    var argv = List<str>();
    ref argv.push(exe);
    for a in c.args { ref argv.push(a); }
    // the path is quoted when it has spaces: an unquoted one would let
    // C:\Program.exe run in its place
    let cmd = process.commandLine(argv);
    var deps = List<u16>();
    for d in c.dependencies {
        windows.encodeInto(ref deps, d.cstr(), d.len());
        ref deps.push(0);
    }
    ref deps.push(0);
    ref deps.push(0);
    let wname = windows.wide(c.name);
    let wdisp = windows.wide(c.displayName.isEmpty() ? c.name : c.displayName);
    let wcmd = windows.wide(cmd);
    let wacct = windows.wide(c.account);
    let wpass = windows.wide(c.password);
    let scm = openScm(SC_MANAGER_CONNECT | SC_MANAGER_CREATE_SERVICE)?;
    defer CloseServiceHandle(scm);
    let h = CreateServiceW(scm, wname.asSlice().data(), wdisp.asSlice().data(), u32(SERVICE_ALL_ACCESS), u32(SERVICE_WIN32_OWN_PROCESS),
        u32.wrap(startTypeCode(c.start)), 1, wcmd.asSlice().data(), mem.null<u16>(), mem.null<u32>(),
        c.dependencies.len() > 0 ? deps.asSlice().data() : mem.null<u16>(), wideOrNull(wacct, c.account), wideOrNull(wpass, c.password));
    if h == 0 { return windows.lastError("CreateServiceW {c.name}"); }
    defer CloseServiceHandle(h);
    if !c.description.isEmpty() {
        // SERVICE_DESCRIPTIONW: lpDescription
        let wd = windows.wide(c.description);
        var p = wd.asSlice().data();
        if ChangeServiceConfig2W(h, 1, mem.cast<u8>(mem.addr(p))) == 0 { return windows.lastError("ChangeServiceConfig2W(description) {c.name}"); }
    }
    if c.delayedAutoStart && c.start == .Auto {
        // SERVICE_DELAYED_AUTO_START_INFO: fDelayedAutostart
        var i32 on = 1;
        if ChangeServiceConfig2W(h, 3, mem.cast<u8>(mem.addr(on))) == 0 { return windows.lastError("ChangeServiceConfig2W(delayed start) {c.name}"); }
    }
    if c.restartOnFailure {
        // SC_ACTION { Type SC_ACTION_RESTART, Delay } three times, then
        // SERVICE_FAILURE_ACTIONSW: dwResetPeriod (a day), lpRebootMsg,
        // lpCommand, cActions (24), lpsaActions (32)
        var [6]u32 acts;
        for k in 0..3 {
            acts[k * 2] = 1;
            acts[k * 2 + 1] = u32.wrap(c.restartDelayMs);
        }
        var [5]int fa;
        fa[0] = 86400;
        fa[1] = 0;
        fa[2] = 0;
        fa[3] = 3;
        fa[4] = core.bitcast<int>(mem.addr(acts));
        if ChangeServiceConfig2W(h, 2, mem.cast<u8>(mem.addr(fa))) == 0 { return windows.lastError("ChangeServiceConfig2W(failure actions) {c.name}"); }
    }
}

// uninstall deletes a service. A running one is removed once it stops
// and every handle to it is closed.
fn uninstall(str name) : void ! windows.WinError unsafe {
    let scm = openScm(SC_MANAGER_CONNECT)?;
    defer CloseServiceHandle(scm);
    let h = openService(scm, name, DELETE_ACCESS)?;
    defer CloseServiceHandle(h);
    if DeleteService(h) == 0 { return windows.lastError("DeleteService {name}"); }
}

// exists reports whether a service by this name is installed.
fn exists(str name) : bool {
    match query(name) {
        Ok(_) => true,
        Err(e) => e.code != windows.ERROR_SERVICE_DOES_NOT_EXIST,
    }
}

// start asks the SCM to start a service, with optional arguments for its
// service function (after its name in Service.args).
fn start(str name, view List<str> args = []) : void ! windows.WinError unsafe {
    let scm = openScm(SC_MANAGER_CONNECT)?;
    defer CloseServiceHandle(scm);
    let h = openService(scm, name, SERVICE_START)?;
    defer CloseServiceHandle(h);
    var ws = List<List<u16>>();
    for a in args { ref ws.push(windows.wide(a)); }
    var ptrs = List<*u16>();
    for w in ws { ref ptrs.push(w.asSlice().data()); }
    let argv = args.len() > 0 ? mem.cast<*u16>(ptrs.asSlice().data()) : mem.null<*u16>();
    if StartServiceW(h, u32.wrap(args.len()), argv) == 0 { return windows.lastError("StartServiceW {name}"); }
}

fn controlWith(str name, int code, int access, str what) : Status ! windows.WinError unsafe {
    let scm = openScm(SC_MANAGER_CONNECT)?;
    defer CloseServiceHandle(scm);
    let h = openService(scm, name, access | SERVICE_QUERY_STATUS)?;
    defer CloseServiceHandle(h);
    var [7]u32 s;
    if ControlService(h, u32.wrap(code), mem.cast<u32>(mem.addr(s))) == 0 { return windows.lastError("ControlService({what}) {name}"); }
    Status {
        state: stateOf(int(s[1])), pid: 0, exitCode: int(s[3]), serviceExitCode: int(s[4]),
        checkpoint: int(s[5]), waitHint: int(s[6]), controlsAccepted: int(s[2]),
    }
}

// stop asks a service to stop and returns its status then (usually
// StopPending); waitFor waits for Stopped. A service that is not running
// gives ERROR_SERVICE_NOT_ACTIVE.
fn stop(str name) : Status ! windows.WinError { unsafe { controlWith(name, CONTROL_STOP, SERVICE_STOP, "stop") } }

fn pause(str name) : Status ! windows.WinError { unsafe { controlWith(name, CONTROL_PAUSE, SERVICE_PAUSE_CONTINUE, "pause") } }

fn resume(str name) : Status ! windows.WinError { unsafe { controlWith(name, CONTROL_CONTINUE, SERVICE_PAUSE_CONTINUE, "continue") } }

// sendControl sends a user-defined control, 128 to 255; the service sees
// Control.Custom(code).
fn sendControl(str name, int code) : Status ! windows.WinError {
    if code < 128 || code > 255 { return windows.winErr("ControlService: control {code} is not 128 to 255", windows.ERROR_INVALID_PARAMETER); }
    unsafe { controlWith(name, code, SERVICE_USER_DEFINED_CONTROL, "{code}") }
}

// query reports a service's status.
fn query(str name) : Status ! windows.WinError unsafe {
    let scm = openScm(SC_MANAGER_CONNECT)?;
    defer CloseServiceHandle(scm);
    let h = openService(scm, name, SERVICE_QUERY_STATUS)?;
    defer CloseServiceHandle(h);
    // SERVICE_STATUS_PROCESS: SERVICE_STATUS, dwProcessId, dwServiceFlags
    var [9]u32 s;
    var u32 needed = 0;
    if QueryServiceStatusEx(h, 0, mem.cast<u8>(mem.addr(s)), 36, mem.addr(needed)) == 0 { return windows.lastError("QueryServiceStatusEx {name}"); }
    Status {
        state: stateOf(int(s[1])), pid: int(s[7]), exitCode: int(s[3]), serviceExitCode: int(s[4]),
        checkpoint: int(s[5]), waitHint: int(s[6]), controlsAccepted: int(s[2]),
    }
}

// waitFor polls a service's status until it reaches want, for at most
// timeoutMs milliseconds, and returns the status last seen.
fn waitFor(str name, State want, int timeoutMs = 30000) : Status ! windows.WinError {
    var waited = 0;
    loop {
        let s = query(name)?;
        if s.state == want || waited >= timeoutMs { return s; }
        unsafe { Sleep(100); }
        waited += 100;
    }
}
