// Watcher on macOS: a kqueue with an EVFILT_VNODE filter per watched
// path, each on its own O_EVTONLY descriptor (which does not keep a
// volume from unmounting).

@cname("kqueue") extern c fn c_kqueue() : i32;
@cname("kevent") extern c fn c_kevent(i32 kq, *u8 changes, i32 nchanges, *u8 events, i32 nevents, *i64 timeout) : i32;

const EVFILT_VNODE = -4;
const EV_ADD = 1;
const EV_ENABLE = 4;
const EV_CLEAR = 32;
const NOTE_DELETE = 1;
const NOTE_WRITE = 2;
const NOTE_EXTEND = 4;
const NOTE_ATTRIB = 8;
const NOTE_LINK = 16;
const NOTE_RENAME = 32;
const NOTE_REVOKE = 64;
const O_EVTONLY = 32768;

// struct kevent: ident u64, filter i16, flags u16, fflags u32, data i64, udata
const KEVENT_SIZE = 32;

// watcher starts watching nothing; add paths to it.
fn watcher() : Watcher ! SysError unsafe {
    let kq = c_kqueue();
    if kq < 0 { return lastError("kqueue"); }
    c_fcntl(kq, F_SETFD, FD_CLOEXEC);
    Watcher { fd: kq, entries: [] }
}

impl Watcher {
    // add watches a file or directory and returns its id.
    fn add(ref self, str path) : int ! SysError unsafe {
        for e in self.entries {
            if e.path == path { return e.id; }
        }
        let fd = c_open(path.cstr(), i32.wrap(O_EVTONLY | O_CLOEXEC));
        if fd < 0 { return lastError("open {path}"); }
        var [4]u64 kev;
        let k = mem.cast<u8>(mem.addr(kev));
        memset(k, 0, KEVENT_SIZE);
        mem.cast<u64>(k)[0] = u64(int(fd));
        mem.cast<i16>(mem.offset(k, 8))[0] = i16(EVFILT_VNODE);
        mem.cast<u16>(mem.offset(k, 10))[0] = u16(EV_ADD | EV_ENABLE | EV_CLEAR);
        mem.cast<u32>(mem.offset(k, 12))[0] = u32(NOTE_DELETE | NOTE_WRITE | NOTE_EXTEND | NOTE_ATTRIB | NOTE_LINK | NOTE_RENAME | NOTE_REVOKE);
        if c_kevent(self.fd, k, 1, mem.null<u8>(), 0, mem.null<i64>()) < 0 {
            let e = errno();
            c_close(fd);
            return sysErr("kevent(EVFILT_VNODE) {path}", e);
        }
        let id = int(fd);
        ref self.entries.push(WatchEntry { id: id, path: path, fd: fd });
        id
    }

    // remove stops watching the path with this id: closing its descriptor
    // removes its filter.
    fn remove(ref self, int id) : void ! SysError unsafe {
        let i = self.indexOf(id);
        if i == null { return sysErr("Watcher.remove: no watch {id}", EINVAL); }
        c_close(self.entries[i].fd);
        ref self.entries.remove(i);
    }

    // read waits up to timeoutMs milliseconds (-1: no limit) for changes
    // and returns them; empty on a timeout.
    fn read(ref self, int timeoutMs = -1) : List<Change> ! SysError unsafe {
        var [2]i64 ts;
        ts[0] = timeoutMs / 1000;
        ts[1] = (timeoutMs % 1000) * 1000000;
        let tp = timeoutMs < 0 ? mem.null<i64>() : mem.cast<i64>(mem.addr(ts));
        var [256]u64 raw;     // 64 struct kevents
        let evs = mem.cast<u8>(mem.addr(raw));
        var n = 0;
        loop {
            n = int(c_kevent(self.fd, mem.null<u8>(), 0, evs, 64, tp));
            if n >= 0 { break; }
            if errno() != EINTR { return lastError("kevent"); }
        }
        var out = List<Change>();
        var i = 0;
        while i < n {
            let k = mem.offset(evs, i * KEVENT_SIZE);
            let id = int(mem.cast<u64>(k)[0]);
            let ff = int(mem.cast<u32>(mem.offset(k, 12))[0]);
            let path = self.pathOf(id);
            if (ff & (NOTE_WRITE | NOTE_EXTEND)) != 0 { ref out.push(Change { watch: id, path: path, name: "", kind: .Modified, isDir: false }); }
            if (ff & (NOTE_ATTRIB | NOTE_LINK)) != 0 { ref out.push(Change { watch: id, path: path, name: "", kind: .Attrib, isDir: false }); }
            if (ff & NOTE_RENAME) != 0 { ref out.push(Change { watch: id, path: path, name: "", kind: .Renamed, isDir: false }); }
            if (ff & (NOTE_DELETE | NOTE_REVOKE)) != 0 { ref out.push(Change { watch: id, path: path, name: "", kind: .Removed, isDir: false }); }
            i += 1;
        }
        out
    }

    fn close(ref self) unsafe {
        for e in self.entries { c_close(e.fd); }
        ref self.entries.clear();
        if self.fd >= 0 {
            c_close(self.fd);
            self.fd = -1;
        }
    }
}
