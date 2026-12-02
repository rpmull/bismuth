// single on Windows: a named mutex (Local\<appId>) says which instance is
// the primary, and a named pipe (\\.\pipe\<appId>-<user>) carries the
// later launches' frames to it. The pipe refuses remote clients.

import std.os.windows;

@link("kernel32") extern c fn CreateMutexW(*u8 attrs, i32 initialOwner, *u16 name) : int;
@link("kernel32") extern c fn CloseHandle(int h) : i32;
@link("kernel32") extern c fn GetLastError() : u32;
@link("kernel32") extern c fn SetLastError(u32 code);
@link("kernel32") extern c fn CreateNamedPipeW(*u16 name, u32 openMode, u32 pipeMode, u32 maxInstances, u32 outSize, u32 inSize, u32 timeoutMs, *u8 attrs) : int;
@link("kernel32") extern c fn ConnectNamedPipe(int h, *u8 overlapped) : i32;
@link("kernel32") extern c fn DisconnectNamedPipe(int h) : i32;
@link("kernel32") extern c fn CreateFileW(*u16 name, u32 access, u32 share, *u8 attrs, u32 disposition, u32 flags, int template) : int;
@link("kernel32") extern c fn WaitNamedPipeW(*u16 name, u32 timeoutMs) : i32;
@link("kernel32") extern c fn ReadFile(int h, *u8 buf, u32 n, *u32 got, *u8 overlapped) : i32;
@link("kernel32") extern c fn WriteFile(int h, *u8 buf, u32 n, *u32 put, *u8 overlapped) : i32;
@link("kernel32") extern c fn FlushFileBuffers(int h) : i32;

const ERROR_FILE_NOT_FOUND = 2;
const ERROR_ALREADY_EXISTS = 183;
const ERROR_PIPE_BUSY = 231;
const ERROR_PIPE_CONNECTED = 535;
const PIPE_ACCESS_DUPLEX = 3;
const FILE_FLAG_FIRST_PIPE_INSTANCE = 524288;
const PIPE_REJECT_REMOTE_CLIENTS = 8;     // PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT are 0
const GENERIC_READ = 2147483648;
const GENERIC_WRITE = 1073741824;
const OPEN_EXISTING = 3;

struct SysState {
    int mutex;
    int pipe;
    str pipeName;
    int released;           // atomic
    int stopped;            // atomic: the server has closed the pipe
}

// pipeName is the pipe's name: the app and the user, so each user who
// shares a session (or the machine, through Local\ per session) has one.
fn pipeName(view str appId) : str {
    let user = os.env("USERNAME") ?? "user";
    var b = StrBuf.new();
    for i in 0..user.len() {
        let c = user.byteAt(i);
        let ok = (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || (c >= 48 && c <= 57) || c == 45 || c == 95 || c == 46;
        ref b.writeByte(ok ? c : u8(95));
    }
    "\\\\.\\pipe\\{appId}-{b.str()}"
}

fn sysAcquire(view str appId, Chan<Message> ch) : *SysState? ! SingleError unsafe {
    let mname = windows.wide("Local\\{appId}");
    SetLastError(0);
    let mutex = CreateMutexW(mem.null<u8>(), 0, mname.asSlice().data());
    if mutex == 0 { return SingleError.Io("CreateMutexW: error {GetLastError()}"); }
    if int(GetLastError()) == ERROR_ALREADY_EXISTS {
        CloseHandle(mutex);
        return null;
    }
    let name = pipeName(appId);
    let w = windows.wide(name);
    let pipe = CreateNamedPipeW(w.asSlice().data(), u32(PIPE_ACCESS_DUPLEX | FILE_FLAG_FIRST_PIPE_INSTANCE), u32(PIPE_REJECT_REMOTE_CLIENTS),
        1, 65536, 65536, 0, mem.null<u8>());
    if pipe == -1 || pipe == 0 {
        let e = GetLastError();
        CloseHandle(mutex);
        return SingleError.Io("CreateNamedPipeW {name}: error {e}");
    }
    let st = mem.alloc<SysState>(1);
    mem.write(st, 0, SysState { mutex: mutex, pipe: pipe, pipeName: name, released: 0, stopped: 0 });
    let t = spawn serve(core.bitcast<int>(mem.cast<u8>(st)), ch.sender());
    t.detach();
    st
}

// serve answers the pipe's clients one at a time until release. The
// pipe calls block, so they run in blocking().
async fn serve(int stAddr, Sender<Message> out) unsafe {
    let st = mem.cast<SysState>(core.bitcast<*u8>(stAddr));
    let h = st[0].pipe;
    loop {
        let ok = blocking(() => ConnectNamedPipe(h, mem.null<u8>()) != 0 || int(GetLastError()) == ERROR_PIPE_CONNECTED);
        if core.atomicLoad(mem.addr(st[0].released)) != 0 { break; }
        if !ok {
            // a client that left before we saw it (ERROR_NO_DATA): reset the pipe
            DisconnectNamedPipe(h);
            if !sleep(50.ms) { break; }
            continue;
        }
        let m = blocking(() => receive(h));
        DisconnectNamedPipe(h);
        if m != null { out.send(m); }
        // a send that unwound (the task cancelled while the channel was
        // full) leaves the task unwinding: this body gets no unwind
        // checks, so stop here rather than wait on the pipe again (#661)
        if core.taskUnwinding() { break; }
    }
    CloseHandle(h);
    core.atomicStore(mem.addr(st[0].stopped), 1);
}

// receive reads one frame from a connected pipe and acknowledges it.
fn receive(int h) : Message? unsafe {
    let head = readN(h, 8);
    let n = frameLength(head);
    if n == null { return null; }
    let body = readN(h, n);
    if body.len() != n { return null; }
    let m = parseMessage(bytesText(body));
    if m == null { return null; }
    var u8 ack = 1;
    var u32 put = 0;
    WriteFile(h, mem.addr(ack), 1, mem.addr(put), mem.null<u8>());
    FlushFileBuffers(h);
    m
}

// readN reads n bytes, or fewer when the other side stops.
fn readN(int h, int n) : List<u8> unsafe {
    var out = List<u8>.withCapacity(n);
    let buf = mem.alloc<u8>(max(n, 1));
    defer mem.free(buf);
    var have = 0;
    while have < n {
        var u32 got = 0;
        if ReadFile(h, mem.offset(buf, have), u32.wrap(n - have), mem.addr(got), mem.null<u8>()) == 0 || got == 0 { break; }
        have += int(got);
    }
    for i in 0..have { ref out.push(buf[i]); }
    out
}

fn writeAllTo(int h, view List<u8> data) : bool unsafe {
    let p = data.asSlice().data();
    var done = 0;
    while done < data.len() {
        var u32 put = 0;
        if WriteFile(h, mem.offset(p, done), u32.wrap(data.len() - done), mem.addr(put), mem.null<u8>()) == 0 || put == 0 { return false; }
        done += int(put);
    }
    true
}

// openPipe connects to the primary's pipe, waiting while it is busy or
// not made yet; -1 when the time is up.
fn openPipe(view str name, int deadline) : int unsafe {
    let w = windows.wide(name);
    loop {
        let h = CreateFileW(w.asSlice().data(), u32(GENERIC_READ | GENERIC_WRITE), 0, mem.null<u8>(), u32(OPEN_EXISTING), 0, 0);
        if h != -1 { return h; }
        let e = int(GetLastError());
        if time.unixMillis() >= deadline { return -1; }
        if e == ERROR_PIPE_BUSY {
            WaitNamedPipeW(w.asSlice().data(), 200);
        } else if !sleep(50.ms) {
            return -1;
        }
    }
}

fn sysSend(view str appId, List<u8> data, Duration timeout) : void ! SingleError unsafe {
    let name = pipeName(appId);
    let h = openPipe(name, time.unixMillis() + timeout.nanos / 1000000);
    if h == -1 { return SingleError.NoAnswer("{name}: the primary instance did not answer"); }
    defer CloseHandle(h);
    if !writeAllTo(h, data) { return SingleError.NoAnswer("{name}: sending failed (error {GetLastError()})"); }
    let ack = readN(h, 1);
    if ack.len() != 1 || ack[0] != 1 { return SingleError.NoAnswer("{name}: no answer from the primary instance"); }
}

fn sysRelease(*SysState st) unsafe {
    if core.atomicXchg(mem.addr(st[0].released), 1) != 0 { return; }
    CloseHandle(st[0].mutex);
    // wake the server out of ConnectNamedPipe; it closes the pipe and ends
    let w = windows.wide(st[0].pipeName);
    let h = CreateFileW(w.asSlice().data(), u32(GENERIC_READ | GENERIC_WRITE), 0, mem.null<u8>(), u32(OPEN_EXISTING), 0, 0);
    if h != -1 { CloseHandle(h); }
    // the pipe's name is free once the server has closed it, so the next
    // acquire can make it again
    var n = 0;
    while core.atomicLoad(mem.addr(st[0].stopped)) == 0 && n < 200 {
        if !sleep(10.ms) { break; }
        n += 1;
    }
}
