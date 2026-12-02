// mapfile: hostmem.bi maps no files on Windows (its file checks skip).

fn mapRead(str path, int size) : *u8 unsafe { mem.null<u8>() }
fn mapAnon(int size) : *u8 unsafe { mem.null<u8>() }
fn unmap(*u8 p, int size) {}
fn readAt(str path, *u8 p, int n, int off) : int { -1 }
fn dropCache(str path) {}
