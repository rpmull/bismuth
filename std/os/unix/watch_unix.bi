// File watching: one small API over inotify (Linux, watch_linux.bi) and
// kqueue's EVFILT_VNODE (macOS, watch_darwin.bi).
//
//   var w = unix.watcher()?;
//   defer ref w.close();
//   let id = ref w.add("/etc/phosphorus")?;
//   loop {
//       let changes = ref w.read(1000)?;   // waits up to a second
//       for c in changes { print("{c.kind} {c.path}/{c.name}"); }
//   }
//
// What each system reports differs. inotify names the entry that changed
// inside a watched directory (Change.name); kqueue only says that the
// directory changed (kind Modified, name ""), and keeps a descriptor open
// per watched path. Neither watches subdirectories by itself.

// ChangeKind is what happened to a watched path, or to an entry in it.
enum ChangeKind {
    Created,    // an entry was created or moved in (Linux)
    Modified,   // file contents written; macOS: also a directory's entries changed
    Attrib,     // permissions, owner, times or link count
    Removed,    // deleted (the entry, or with name "" the watched path itself)
    Renamed,    // moved away (the entry, or with name "" the watched path itself)
    Overflow,   // events were lost (Linux's queue overflowed): rescan
}

// Change is one event from Watcher.read.
struct Change {
    int        watch;   // the id add returned; -1 for Overflow
    str        path;    // the watched path
    str        name;    // the entry inside a watched directory, or ""
    ChangeKind kind;
    bool       isDir;   // the entry is a directory (Linux)
}

// WatchEntry is one watched path: its id and (macOS) its descriptor.
struct WatchEntry {
    int id;
    str path;
    i32 fd;
}

// Watcher watches files and directories. fd() can be polled for
// readability. Close it with close() (or defer).
struct Watcher {
    priv i32              fd;
    priv List<WatchEntry> entries;
}

impl Watcher {
    // fd is the inotify or kqueue descriptor, for poll.
    fn fd(view self) : i32 { self.fd }

    // paths lists what is being watched.
    fn paths(view self) : List<str> { self.entries.map(e => e.path) }

    fn pathOf(view self, int id) : str {
        for e in self.entries {
            if e.id == id { return e.path; }
        }
        ""
    }

    fn indexOf(view self, int id) : int? {
        var i = 0;
        while i < self.entries.len() {
            if self.entries[i].id == id { return i; }
            i += 1;
        }
        null
    }
}
