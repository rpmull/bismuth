// sort.bi in the self-hosted subset: the same xorshift input in a
// wrapping int (>> masked to shift in zeros, as u64's does), a quicksort
// written out (median of three, insertion sort below 16), and the u64
// hash printed unsigned.

fn insertion(ref List<int> xs, int lo, int hi) {
    var i = lo + 1;
    while i <= hi {
        let v = xs[i];
        var j = i - 1;
        while j >= lo && xs[j] > v {
            xs[j + 1] = xs[j];
            j -= 1;
        }
        xs[j + 1] = v;
        i += 1;
    }
}

fn quicksort(ref List<int> xs, int lo0, int hi0) {
    var lo = lo0;
    var hi = hi0;
    while hi - lo > 16 {
        let mid = lo + (hi - lo) / 2;
        if xs[mid] < xs[lo] { let t = xs[mid]; xs[mid] = xs[lo]; xs[lo] = t; }
        if xs[hi] < xs[lo] { let t = xs[hi]; xs[hi] = xs[lo]; xs[lo] = t; }
        if xs[hi] < xs[mid] { let t = xs[hi]; xs[hi] = xs[mid]; xs[mid] = t; }
        let p = xs[mid];
        var i = lo;
        var j = hi;
        while i <= j {
            while xs[i] < p { i += 1; }
            while xs[j] > p { j -= 1; }
            if i <= j {
                let t = xs[i];
                xs[i] = xs[j];
                xs[j] = t;
                i += 1;
                j -= 1;
            }
        }
        // recurse into the smaller side, loop on the larger
        if j - lo < hi - i {
            quicksort(ref xs, lo, j);
            lo = i;
        } else {
            quicksort(ref xs, i, hi);
            hi = j;
        }
    }
    insertion(ref xs, lo, hi);
}

// unsigned renders a wrapped int as the u64 it holds.
fn unsigned(int v) : str {
    if v >= 0 { return "{v}"; }
    let q = ((v >> 1) & 0x7FFFFFFFFFFFFFFF) / 5;
    let r = v - q * 10;
    "{q}{r}"
}

fn main() {
    let n = 5000000;
    var xs = List<int>.withCapacity(n);
    var x = 88172645463325252;
    for i in 0..n {
        x = x ^ (x << 13);
        x = x ^ ((x >> 7) & 0x1FFFFFFFFFFFFFF);
        x = x ^ (x << 17);
        ref xs.push((x >> 20) & 0xFFFFFFFFFFF);
    }
    quicksort(ref xs, 0, n - 1);
    var h = 0;
    for v in xs { h = h * 31 + v; }
    print("{xs[0]} {xs[n - 1]} {unsigned(h)}");
}
