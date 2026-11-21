// inotify (inotify(7)): the raw interface, and Watcher on top of it.

@cname("inotify_init1") extern c fn c_inotify_init1(i32 flags) : i32;
@cname("inotify_add_watch") extern c fn c_inotify_add_watch(i32 fd, *u8 path, u32 mask) : i32;
@cname("inotify_rm_watch") extern c fn c_inotify_rm_watch(i32 fd, i32 wd) : i32;

// inotify event bits (linux/inotify.h)
const IN_ACCESS = 1;
const IN_MODIFY = 2;
const IN_ATTRIB = 4;
const IN_CLOSE_WRITE = 8;
const IN_CLOSE_NOWRITE = 16;
const IN_OPEN = 32;
const IN_MOVED_FROM = 64;
const IN_MOVED_TO = 128;
const IN_CREATE = 256;
const IN_DELETE = 512;
const IN_DELETE_SELF = 1024;
const IN_MOVE_SELF = 2048;
const IN_ALL_EVENTS = 4095;
// set in events only
const IN_UNMOUNT = 8192;
const IN_Q_OVERFLOW = 16384;
const IN_IGNORED = 32768;
// add_watch options
const IN_ONLYDIR = 16777216;
const IN_DONT_FOLLOW = 33554432;
const IN_EXCL_UNLINK = 67108864;
const IN_MASK_CREATE = 268435456;
const IN_MASK_ADD = 536870912;
const IN_ISDIR = 1073741824;
const IN_ONESHOT = 2147483648;

// The events Watcher asks for.
const WATCH_MASK = 4038;    // MODIFY | ATTRIB | MOVED_FROM | MOVED_TO | CREATE | DELETE | DELETE_SELF | MOVE_SELF

// InotifyEvent is one struct inotify_event.
struct InotifyEvent {
    int wd;         // the watch descriptor; -1 for IN_Q_OVERFLOW
    u32 mask;       // IN_* bits
    u32 cookie;     // pairs IN_MOVED_FROM with its IN_MOVED_TO
    str name;       // the entry inside a watched directory, or ""

    fn has(view self, int bits) : bool { (int(self.mask) & bits) != 0 }
}

// parseInotifyEvents decodes the struct inotify_event records read from an
// inotify descriptor: wd (i32), mask, cookie, len (u32), then len bytes of
// NUL-padded name. A record cut short ends the list.
fn parseInotifyEvents(view List<u8> data) : List<InotifyEvent> unsafe {
    let s = data.asSlice();
    parseEvents(s.data(), s.len())
}

fn parseEvents(*u8 p, int n) : List<InotifyEvent> unsafe {
    var out = List<InotifyEvent>();
    var off = 0;
    while off + 16 <= n {
        let h = mem.cast<u32>(mem.offset(p, off));
        let len = int(h[3]);
        if off + 16 + len > n { break; }
        let name = mem.offset(p, off + 16);
        var k = 0;
        while k < len && name[k] != 0 { k += 1; }
        ref out.push(InotifyEvent {
            wd: int(i32.wrap(int(h[0]))),
            mask: h[1],
            cookie: h[2],
            name: k > 0 ? core.strFromBytes(name, k) : "",
        });
        off += 16 + len;
    }
    out
}

// Inotify is an inotify instance. fd() can be polled for readability.
struct Inotify {
    priv i32 fd;
}

// inotifyInit creates an inotify instance (close-on-exec).
fn inotifyInit(bool nonBlocking = false) : Inotify ! SysError unsafe {
    let fd = c_inotify_init1(i32.wrap(O_CLOEXEC | (nonBlocking ? O_NONBLOCK : 0)));
    if fd < 0 { return lastError("inotify_init1"); }
    Inotify { fd: fd }
}

impl Inotify {
    fn fd(view self) : i32 { self.fd }

    // addWatch watches path for the IN_* events in mask and returns the
    // watch descriptor (the same one again for a path already watched).
    fn addWatch(view self, str path, int mask) : int ! SysError unsafe {
        let wd = c_inotify_add_watch(self.fd, path.cstr(), u32.wrap(mask));
        if wd < 0 { return lastError("inotify_add_watch {path}"); }
        int(wd)
    }

    fn rmWatch(view self, int wd) : void ! SysError unsafe {
        if c_inotify_rm_watch(self.fd, i32.wrap(wd)) != 0 { return lastError("inotify_rm_watch"); }
    }

    // read waits up to timeoutMs milliseconds (-1: no limit) for events
    // and returns those queued; empty on a timeout, or when the instance
    // is non-blocking and none are queued.
    fn read(view self, int timeoutMs = -1) : List<InotifyEvent> ! SysError unsafe {
        if !waitReadable(self.fd, timeoutMs)? { return List<InotifyEvent>(); }
        var [2048]u64 raw;     // 16 KiB: room for 16 events with the longest names
        let p = mem.cast<u8>(mem.addr(raw));
        let n = readRetry(self.fd, p, 16384);
        if n < 0 {
            if errno() == EAGAIN { return List<InotifyEvent>(); }
            return lastError("read(inotify)");
        }
        parseEvents(p, n)
    }

    fn close(ref self) unsafe {
        if self.fd >= 0 {
            c_close(self.fd);
            self.fd = -1;
        }
    }
}

// ---------------------------------------------------------------- Watcher

// watcher starts watching nothing; add paths to it.
fn watcher() : Watcher ! SysError {
    let ino = inotifyInit()?;
    Watcher { fd: ino.fd(), entries: [] }
}

impl Watcher {
    // add watches a file or directory and returns its id. Adding a path
    // again returns the same id.
    fn add(ref self, str path) : int ! SysError unsafe {
        let wd = c_inotify_add_watch(self.fd, path.cstr(), u32(WATCH_MASK));
        if wd < 0 { return lastError("inotify_add_watch {path}"); }
        let id = int(wd);
        if self.indexOf(id) == null { ref self.entries.push(WatchEntry { id: id, path: path, fd: -1 }); }
        id
    }

    // remove stops watching the path with this id.
    fn remove(ref self, int id) : void ! SysError unsafe {
        let i = self.indexOf(id);
        if i == null { return sysErr("Watcher.remove: no watch {id}", EINVAL); }
        ref self.entries.remove(i);
        if c_inotify_rm_watch(self.fd, i32.wrap(id)) != 0 { return lastError("inotify_rm_watch"); }
    }

    // read waits up to timeoutMs milliseconds (-1: no limit) for changes
    // and returns them; empty on a timeout.
    fn read(ref self, int timeoutMs = -1) : List<Change> ! SysError unsafe {
        let ino = Inotify { fd: self.fd };
        let evs = ino.read(timeoutMs)?;
        var out = List<Change>();
        for e in evs {
            if e.has(IN_Q_OVERFLOW) {
                ref out.push(Change { watch: -1, path: "", name: "", kind: .Overflow, isDir: false });
                continue;
            }
            let path = self.pathOf(e.wd);
            let dir = e.has(IN_ISDIR);
            if e.has(IN_CREATE) || e.has(IN_MOVED_TO) { ref out.push(Change { watch: e.wd, path: path, name: e.name, kind: .Created, isDir: dir }); }
            if e.has(IN_MODIFY) { ref out.push(Change { watch: e.wd, path: path, name: e.name, kind: .Modified, isDir: dir }); }
            if e.has(IN_ATTRIB) { ref out.push(Change { watch: e.wd, path: path, name: e.name, kind: .Attrib, isDir: dir }); }
            if e.has(IN_DELETE) || e.has(IN_DELETE_SELF) { ref out.push(Change { watch: e.wd, path: path, name: e.name, kind: .Removed, isDir: dir }); }
            if e.has(IN_MOVED_FROM) || e.has(IN_MOVE_SELF) { ref out.push(Change { watch: e.wd, path: path, name: e.name, kind: .Renamed, isDir: dir }); }
            // the kernel dropped the watch (path deleted, file system unmounted)
            if e.has(IN_IGNORED) {
                let i = self.indexOf(e.wd);
                if i != null { ref self.entries.remove(i); }
            }
        }
        out
    }

    fn close(ref self) unsafe {
        if self.fd >= 0 {
            c_close(self.fd);
            self.fd = -1;
        }
        ref self.entries.clear();
    }
}
