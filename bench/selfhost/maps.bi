// maps.bi in the self-hosted subset: the open-addressing map of maps.c
// (same hash, growth at 3/4 and probing), written out over Lists.

fn hh(int x0) : int {
    var x = x0;
    x = x ^ ((x >> 33) & 0x7FFFFFFF);
    x = x * -49064778989728563;
    x = x ^ ((x >> 33) & 0x7FFFFFFF);
    x = x * -4265267296055464877;
    x = x ^ ((x >> 33) & 0x7FFFFFFF);
    x
}

struct Map {
    List<int> keys;
    List<int> vals;
    List<bool> used;
    int n;
    int cap;
}

fn newMap() : Map { Map { keys: List<int>(), vals: List<int>(), used: List<bool>(), n: 0, cap: 0 } }

fn ins(ref Map m, int k, int v) {
    let mask = m.cap - 1;
    var i = hh(k) & mask;
    while m.used[i] {
        if m.keys[i] == k {
            m.vals[i] = v;
            return;
        }
        i = (i + 1) & mask;
    }
    m.keys[i] = k;
    m.vals[i] = v;
    m.used[i] = true;
    m.n += 1;
}

fn grow(ref Map m) {
    let nc = if m.cap == 0 { 8 } else { m.cap * 2 };
    var nm = Map { keys: List<int>.withCapacity(nc), vals: List<int>.withCapacity(nc), used: List<bool>.withCapacity(nc), n: 0, cap: nc };
    var i = 0;
    while i < nc {
        ref nm.keys.push(0);
        ref nm.vals.push(0);
        ref nm.used.push(false);
        i += 1;
    }
    i = 0;
    while i < m.cap {
        if m.used[i] { ins(ref nm, m.keys[i], m.vals[i]); }
        i += 1;
    }
    m = nm;
}

fn set(ref Map m, int k, int v) {
    if (m.n + 1) * 4 > m.cap * 3 { grow(ref m); }
    ins(ref m, k, v);
}

// get returns the value at k, or fallback.
fn get(view Map m, int k, int fallback) : int {
    if m.cap == 0 { return fallback; }
    let mask = m.cap - 1;
    var i = hh(k) & mask;
    while m.used[i] {
        if m.keys[i] == k { return m.vals[i]; }
        i = (i + 1) & mask;
    }
    fallback
}

fn main() {
    var m = newMap();
    let n = 2000000;
    var i = 0;
    while i < n {
        set(ref m, i * 7919 % 4000037, i);
        i += 1;
    }
    var s = 0;
    i = 0;
    while i < n * 2 {
        s += get(m, i, 1);
        i += 1;
    }
    print("{m.n} {s}");
}
