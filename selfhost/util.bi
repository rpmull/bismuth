// util: small data structures shared by the self-hosted compiler.

import std.os;

// StrMap maps strings to ints with open addressing. Lookups of a missing
// key return -1, so every stored value must be >= 0.
struct StrMap {
    List<str> keys;
    List<int> vals;
    List<bool> used;
    int count;
    int mask;
}

impl StrMap {
    fn new() : StrMap {
        var m = StrMap { keys: List<str>(), vals: List<int>(), used: List<bool>(), count: 0, mask: 15 };
        var i = 0;
        while i < 16 {
            ref m.keys.push("");
            ref m.vals.push(0);
            ref m.used.push(false);
            i += 1;
        }
        m
    }

    fn get(view self, view str k) : int {
        var i = hashStr(k) & self.mask;
        while self.used[i] {
            if self.keys[i] == k { return self.vals[i]; }
            i = (i + 1) & self.mask;
        }
        -1
    }

    fn has(view self, view str k) : bool { self.get(k) >= 0 }

    fn put(ref self, str k, int v) {
        if (self.count + 1) * 2 > self.mask { ref self.grow(); }
        var i = hashStr(k) & self.mask;
        while self.used[i] {
            if self.keys[i] == k {
                self.vals[i] = v;
                return;
            }
            i = (i + 1) & self.mask;
        }
        self.used[i] = true;
        self.keys[i] = k;
        self.vals[i] = v;
        self.count += 1;
    }

    fn grow(ref self) {
        let n = (self.mask + 1) * 2;
        var nk = List<str>();
        var nv = List<int>();
        var nu = List<bool>();
        var i = 0;
        while i < n {
            ref nk.push("");
            ref nv.push(0);
            ref nu.push(false);
            i += 1;
        }
        let nm = n - 1;
        var j = 0;
        while j <= self.mask {
            if self.used[j] {
                var h = hashStr(self.keys[j]) & nm;
                while nu[h] { h = (h + 1) & nm; }
                nu[h] = true;
                nk[h] = self.keys[j];
                nv[h] = self.vals[j];
            }
            j += 1;
        }
        self.keys = nk;
        self.vals = nv;
        self.used = nu;
        self.mask = nm;
    }
}

fn hashStr(view str s) : int {
    var h = 5381;
    var i = 0;
    let n = s.len();
    while i < n {
        h = ((h * 33) + int(s.byteAt(i))) & 268435455;
        i += 1;
    }
    h
}

// IntMap maps non-negative ints to ints; missing keys read as -1.
struct IntMap {
    List<int> keys;
    List<int> vals;
    int count;
    int mask;
}

impl IntMap {
    fn new() : IntMap {
        var m = IntMap { keys: List<int>(), vals: List<int>(), count: 0, mask: 15 };
        var i = 0;
        while i < 16 {
            ref m.keys.push(-1);
            ref m.vals.push(0);
            i += 1;
        }
        m
    }

    // withSize makes a map that holds n keys without growing.
    fn withSize(int n) : IntMap {
        var size = 16;
        while size < n * 2 { size *= 2; }
        IntMap { keys: ints(size, -1), vals: ints(size, 0), count: 0, mask: size - 1 }
    }

    fn get(view self, int k) : int {
        var i = hashInt(k) & self.mask;
        while self.keys[i] >= 0 {
            if self.keys[i] == k { return self.vals[i]; }
            i = (i + 1) & self.mask;
        }
        -1
    }

    fn put(ref self, int k, int v) {
        if (self.count + 1) * 2 > self.mask { ref self.grow(); }
        var i = hashInt(k) & self.mask;
        while self.keys[i] >= 0 {
            if self.keys[i] == k {
                self.vals[i] = v;
                return;
            }
            i = (i + 1) & self.mask;
        }
        self.keys[i] = k;
        self.vals[i] = v;
        self.count += 1;
    }

    fn grow(ref self) {
        let n = (self.mask + 1) * 2;
        var nk = List<int>();
        var nv = List<int>();
        var i = 0;
        while i < n {
            ref nk.push(-1);
            ref nv.push(0);
            i += 1;
        }
        let nm = n - 1;
        var j = 0;
        while j <= self.mask {
            let k = self.keys[j];
            if k >= 0 {
                var h = hashInt(k) & nm;
                while nk[h] >= 0 { h = (h + 1) & nm; }
                nk[h] = k;
                nv[h] = self.vals[j];
            }
            j += 1;
        }
        self.keys = nk;
        self.vals = nv;
        self.mask = nm;
    }
}

fn hashInt(int k) : int { ((k & 268435455) * 40503 + (k >> 28)) & 1073741823 }

// lastByte gives the index of the last byte b in s, or -1.
fn lastByte(view str s, int b) : int {
    var i = s.len() - 1;
    while i >= 0 {
        if int(s.byteAt(i)) == b { return i; }
        i -= 1;
    }
    -1
}

// lineCol renders an offset into src as "line:col".
fn lineCol(view str src, int off) : str {
    var line = 1;
    var col = 1;
    var i = 0;
    while i < off && i < src.len() {
        if src.byteAt(i) == 10 {
            line += 1;
            col = 1;
        } else {
            col += 1;
        }
        i += 1;
    }
    "{line}:{col}"
}

// ints makes a list of n copies of v.
fn ints(int n, int v) : List<int> {
    var out = List<int>.withCapacity(n);
    var i = 0;
    while i < n {
        ref out.push(v);
        i += 1;
    }
    out
}

fn bools(int n, bool v) : List<bool> {
    var out = List<bool>.withCapacity(n);
    var i = 0;
    while i < n {
        ref out.push(v);
        i += 1;
    }
    out
}

fn die(str msg) {
    eprint(msg);
    os.exit(1);
}
