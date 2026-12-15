// QuickJS benchmark: four parts, each prints a checksum to stdout and its
// time to stderr.
function part(name, f) {
    var t = Date.now();
    var r = f();
    eprint(name, Date.now() - t, "ms");
    print(name, r);
}
function fib(n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }
part("fib", function () { return fib(27); });
part("loop", function () {
    var s = 0, a = [];
    for (var i = 0; i < 1000; i++) a.push(i);
    for (var k = 0; k < 4000; k++) {
        for (var j = 0; j < a.length; j++) {
            s = (s + a[j] * (k & 7) ^ j) | 0;
        }
    }
    return s;
});
part("objs", function () {
    var total = 0;
    for (var i = 0; i < 400000; i++) {
        var o = { x: i, y: i + 1, name: "n" + (i & 15) };
        var p = { o: o, z: o.x + o.y };
        total = (total + p.z + p.o.name.length) | 0;
    }
    var m = new Map();
    for (var i = 0; i < 100000; i++) m.set("k" + (i % 5000), i);
    m.forEach(function (v) { total = (total + v) | 0; });
    return total;
});
part("str", function () {
    var parts = [];
    for (var i = 0; i < 60000; i++) parts.push("item" + i);
    var s = parts.join(",");
    var n = 0;
    var words = s.split(",");
    for (var i = 0; i < words.length; i++) {
        if (words[i].indexOf("99") >= 0) n++;
        n += words[i].toUpperCase().charCodeAt(4) & 1;
    }
    var r = s.replace(/item(\d)/g, "<$1>");
    var o = JSON.parse(JSON.stringify({ a: words.slice(0, 20000), b: [1, 2.5, true, null] }));
    return n + r.length + o.a.length;
});
