// linq: every operator, over Lists of numbers, strings and structs.
import std.linq;

struct Person {
    str name;
    int age;
    str city;
}

struct Order {
    int id;
    str customer;
    f64 total;
}

fn main() {
    let List<int> xs = [5, 3, 8, 1, 9, 2, 8, 3];
    let List<int> none = [];

    // ---- filtering and projection
    print("where {xs.query().where(x => x > 3).toList()}");
    print("select {xs.query().select(x => x * 10).toList()} to str {xs.query().select(x => "<{x}>").take(2).toList()}");
    print("where+select {xs.query().where(x => x % 2 == 1).select(x => x * x).toList()}");
    print("where on List {xs.where(x => x > 3).toList()} on Slice {xs.asSlice().sub(0, 4).where(x => x < 5).toList()} {xs.where(x => x > 3).where(x => x < 9).select(x => x * 2).toList()}");
    print("indexed {xs.query().indexed().where(p => p.1 > 7).toList()}");
    print("selectMany {linq.range(1, 4).selectMany(n => linq.repeat(n, n).toList()).toList()}");
    let words = "the quick brown fox".split(" ");
    print("selectMany chars {words.query().take(2).selectMany(w => w.chars().toListOf()).toList()}");
    let List<List<int>> nested = [[1, 2], [], [3], [4, 5, 6]];
    print("flatten {nested.query().flatten().toList()} {nested.query().flatten().sum()}");

    // ---- partitioning
    print("take {xs.query().take(3).toList()} {xs.query().take(0).toList()} {xs.query().take(100).count()}");
    print("skip {xs.query().skip(5).toList()} {xs.query().skip(100).toList()} {xs.query().skip(0).count()}");
    print("takeWhile {xs.query().takeWhile(x => x > 2).toList()} skipWhile {xs.query().skipWhile(x => x > 2).toList()}");
    print("skip+take page 2 {linq.range(0, 20).skip(5).take(5).toList()}");
    print("chunk {xs.query().chunk(3).toList()} {none.query().chunk(2).count()}");

    // ---- sets
    print("distinct {xs.query().distinct().toList()}");
    print("distinctBy {words.query().distinctBy(w => w.len).toList()}");
    print("concat {xs.query().take(2).concat(linq.range(100, 3)).toList()} {none.query().concat(none.query()).count()}");
    print("zip {xs.query().zip(words.query()).toList()}");
    print("zip with {linq.range(1, 3).zip(linq.range(10, 3), (a, b) => a * b).toList()}");

    // ---- ordering
    print("order {xs.query().order().toList()} reverse {xs.query().reverse().toList()}");
    print("orderBy {words.query().orderBy(w => w.len).toList()}");
    print("orderByDescending {words.query().orderByDescending(w => w.len).toList()}");
    print("orderWith {xs.query().orderWith((a, b) => a % 3 < b % 3).toList()}");
    let List<Person> people = [
        Person { name: "ann", age: 31, city: "oslo" },
        Person { name: "bob", age: 25, city: "rome" },
        Person { name: "cyd", age: 31, city: "rome" },
        Person { name: "dee", age: 25, city: "oslo" },
        Person { name: "eve", age: 40, city: "lima" },
        Person { name: "fay", age: 25, city: "lima" },
    ];
    // stable: equal ages keep source order
    print("stable orderBy {people.query().orderBy(p => p.age).select(p => p.name).toList()}");
    print("thenBy {people.query().orderBy(p => p.city).thenBy(p => p.age).select(p => p.name).toList()}");
    print("thenByDescending {people.query().orderByDescending(p => p.age).thenByDescending(p => p.name).select(p => "{p.name}:{p.age}").toList()}");
    print("3 keys {people.query().orderBy(p => p.age).thenBy(p => p.city).thenByDescending(p => p.name).select(p => p.name).toList()}");
    print("ordered then filtered {people.query().orderBy(p => p.name).where(p => p.age < 30).select(p => p.name).toList()}");
    var big = List<int>();
    var u64 seed = 99;
    for i in 0..300 {
        seed = seed * 6364136223846793005 + 1442695040888963407;
        ref big.push(int((seed >> 33) % 1000));
    }
    let mine = big.query().order().toList();
    let theirs = big.sorted();
    print("large sort matches {mine.query().sequenceEqual(theirs.query())} len {mine.len}");
    let stable = linq.range(0, 300).orderBy(i => big[i] % 10).toList();
    var stableOk = true;
    for k in 1..stable.len {
        let a = stable[k - 1];
        let b = stable[k];
        if big[a] % 10 > big[b] % 10 || (big[a] % 10 == big[b] % 10 && a > b) { stableOk = false; }
    }
    print("large stable {stableOk}");

    // ---- grouping and joining
    for g in people.query().groupBy(p => p.city) {
        print("group {g.key} ({g.len()}): {g.items.query().select(p => p.name).joinStr(", ")}");
    }
    let byAge = people.query().groupBy(p => p.age).select(g => "{g.key}x{g.items.len}").toList();
    print("groups by age {byAge}");
    print("grouping format {xs.query().groupBy(x => x % 2 == 0).toList()}");
    let List<Order> orders = [
        Order { id: 1, customer: "bob", total: 9.5 },
        Order { id: 2, customer: "ann", total: 20.0 },
        Order { id: 3, customer: "bob", total: 1.25 },
        Order { id: 4, customer: "zed", total: 3.0 },
    ];
    let joined = people.query().join(orders.query(), p => p.name, o => o.customer, (p, o) => "{p.name}#{o.id}").toList();
    print("join {joined}");
    let spent = people.query()
        .join(orders.query(), p => p.name, o => o.customer, (p, o) => (p.name, o.total))
        .groupBy(t => t.0)
        .select(g => "{g.key}={g.items.query().sum(t => t.1)}")
        .toList();
    print("join+group {spent}");
    print("join empty {people.query().join(none.query(), p => p.age, n => n, (p, n) => n).count()}");

    // ---- element operators
    print("first {xs.query().first()} {xs.query().first(x => x > 5)} firstOrNull {none.query().firstOrNull()} {xs.query().firstOrNull(x => x > 50)} {xs.query().firstOrNull(x => x < 3)}");
    print("firstOrDefault {xs.query().firstOrDefault(-1)} {none.query().firstOrDefault(-1)} {xs.query().firstOrDefault(x => x > 5, -1)} {xs.query().firstOrDefault(x => x > 50, -1)} {words.query().firstOrDefault(w => w.startsWith("b"), "none")} {words.query().firstOrDefault(w => w.startsWith("z"), "none")}");
    print("firstOrDefault on List {xs.firstOrDefault(-1)} {none.firstOrDefault(-1)} {xs.firstOrDefault(x => x > 5, -1)} {none.firstOrDefault(x => x > 5, -1)} on Slice {xs.asSlice().firstOrDefault(x => x < 3, -1)} {none.asSlice().firstOrDefault(-1)}");
    print("where+firstOrDefault {xs.where(x => x % 2 == 0).firstOrDefault(-1)} {xs.where(x => x > 9).firstOrDefault(-1)} {words.where(w => w.len() == 5).firstOrDefault("none")}");
    print("last {xs.query().last()} {xs.query().last(x => x < 5)} lastOrNull {none.query().lastOrNull()} {xs.query().lastOrNull(x => x > 50)}");
    print("single {xs.query().single(x => x == 9)} {linq.repeat(4, 1).single()} singleOrNull {xs.query().singleOrNull(x => x == 8)} {xs.query().singleOrNull(x => x == 9)} {none.query().singleOrNull()} {xs.query().singleOrNull()}");
    print("elementAt {xs.query().elementAt(4)} elementAtOrNull {xs.query().elementAtOrNull(8)} {xs.query().elementAtOrNull(-1)}");

    // ---- quantifiers
    print("any {xs.query().any()} {none.query().any()} {xs.query().any(x => x > 8)} {xs.query().any(x => x > 9)}");
    print("all {xs.query().all(x => x > 0)} {xs.query().all(x => x > 1)} {none.query().all(x => false)}");
    print("contains {xs.query().contains(9)} {xs.query().contains(4)} {words.query().contains("fox")}");
    print("sequenceEqual {linq.range(1, 3).sequenceEqual(linq.range(1, 3))} {linq.range(1, 3).sequenceEqual(linq.range(1, 4))} {linq.range(1, 3).sequenceEqual(linq.range(2, 3))}");

    // ---- aggregates
    print("count {xs.query().count()} {xs.query().count(x => x == 8)} {none.query().count()}");
    print("sum {xs.query().sum()} {none.query().sum()} {orders.query().sum(o => o.total)} floats {linq.repeat(0.5, 4).sum()}");
    print("min {xs.query().min()} max {xs.query().max()} empty {none.query().min()} {none.query().max()} strings {words.query().min() ?? "-"} {words.query().max() ?? "-"}");
    print("minBy {people.query().minBy(p => p.age)?.name ?? "-"} maxBy {people.query().maxBy(p => p.age)?.name ?? "-"} empty {none.query().minBy(x => x)}");
    print("average {xs.query().average()} {none.query().average()} {people.query().average(p => p.age)} {linq.repeat(1.5, 2).average()}");
    print("aggregate {xs.query().aggregate(0, (acc, x) => acc + x)} {xs.query().aggregate((a, b) => a > b ? a : b)} {none.query().aggregate((a, b) => a + b)}");
    print("aggregate str {words.query().aggregate("", (acc, w) => acc.len == 0 ? w : "{acc}+{w}")}");
    print("scan {xs.query().scan(0, (acc, x) => acc + x).toList()}");
    print("joinStr {xs.query().joinStr(" ")} [{none.query().joinStr(",")}]");

    // ---- sources
    print("range {linq.range(3, 4).toList()} {linq.range(3, 0).toList()} {linq.range(3, -2).count()}");
    print("rangeStep {linq.rangeStep(0, 10, 3).toList()} {linq.rangeStep(5, 0, -2).toList()} {linq.rangeStep(0, 0, 1).count()}");
    print("repeat {linq.repeat("ab", 3).toList()} {linq.repeat(1, 0).count()}");
    print("empty {linq.empty<str>().count()} {linq.empty<int>().firstOrNull()}");
    print("from slice {linq.from(xs.asSlice().sub(2, 5)).toList()} slice.query {xs.asSlice().sub(0, 2).query().toList()}");
    print("fromIter {linq.fromIter<char, StrChars>("hello".chars()).where(c => c != 'l').toList()}");

    // ---- collecting
    let m = people.query().toMap(p => p.name);
    let ages = people.query().toMap(p => p.name, p => p.age);
    print("toMap {m.len} {m.get("eve")?.city ?? "-"} ages {ages.get("bob") ?? 0} last wins {xs.query().toMap(x => x % 3, x => x).get(2) ?? 0}");
    let set = xs.query().toSet();
    print("toSet {set.len()} {set.has(9)} {set.has(4)} toSortedSet {xs.query().toSortedSet()}");
    let lookup = people.query().toLookup(p => p.city);
    print("toLookup {lookup.keyCount()} rome {lookup.get("rome").query().select(p => p.name).toList()}");
    var seen = List<str>();
    people.query().where(p => p.age > 30).each(p => { ref seen.push(p.name); });
    print("each {seen}");

    // ---- for loops, reuse, laziness
    var total = 0;
    for x in xs.query().where(x => x < 5) { total += x; }
    print("for loop {total}");
    var calls = 0;
    let lazy = xs.query().select(x => {
        calls += 1;
        x * 2
    });
    print("built, calls {calls}");
    let firstTwo = lazy.take(2).toList();
    print("took 2 {firstTwo}, calls {calls}");
    var pulls = 0;
    let found = linq.range(0, 1000000).select(x => {
        pulls += 1;
        x * x
    }).first(x => x > 50);
    print("first match {found} after {pulls} pulls");
    var q = xs.query().where(x => x != 8);
    let a = ref q.next();
    let b = ref q.next();
    print("manual next {a} {b} rest {q.toList()}");
    // pull a few with next, then finish with a terminal operator
    var p1 = linq.range(1, 3).selectMany(n => linq.repeat(n, n).toList());
    let a1 = ref p1.next();
    let b1 = ref p1.next();
    print("partial selectMany {a1} {b1} rest {p1.toList()}");
    var p2 = xs.query().orderBy(x => x);
    let a2 = ref p2.next();
    print("partial orderBy {a2} rest {p2.toList()}");
    var p3 = xs.query().take(3);
    let a3 = ref p3.next();
    var p4 = xs.query().skip(2);
    let a4 = ref p4.next();
    print("partial take {a3} rest {p3.toList()} skip {a4} rest {p4.count()}");
    var p5 = xs.query().take(2).concat(linq.range(0, 2));
    let a5 = ref p5.next();
    let b5 = ref p5.next();
    let c5 = ref p5.next();
    print("partial concat {a5} {b5} {c5} rest {p5.toList()}");
    var p6 = xs.query().distinct();
    let a6 = ref p6.next();
    var p7 = xs.query().takeWhile(x => x > 2);
    let a7 = ref p7.next();
    var p8 = xs.query().skipWhile(x => x > 2);
    let a8 = ref p8.next();
    print("partial distinct {a6} rest {p6.toList()} takeWhile {a7} rest {p7.toList()} skipWhile {a8} rest {p8.toList()}");
    var p9 = xs.query().scan(0, (acc, x) => acc + x);
    let a9 = ref p9.next();
    var p10 = xs.query().indexed();
    let a10 = ref p10.next();
    var p11 = xs.query().chunk(3);
    let a11 = ref p11.next();
    var p12 = nested.query().flatten();
    let a12 = ref p12.next();
    print("partial scan {a9} rest {p9.toList()} indexed {a10} rest {p10.count()} chunk {a11} rest {p11.toList()} flatten {a12} rest {p12.toList()}");
    var p13 = people.query().groupBy(p => p.age);
    let a13 = ref p13.next();
    print("partial groupBy {a13?.key ?? 0} rest {p13.select(g => g.key).toList()}");
    let base = xs.query().where(x => x > 2);
    print("copies are independent: {base.count()} {base.take(1).toList()} {base.skip(1).count()}");
}

impl StrChars {
    fn toListOf(self) : List<char> {
        var r = List<char>();
        for c in self { ref r.push(c); }
        r
    }
}
