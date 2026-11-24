// std.actions: Event<T> subscribe, emit, unsubscribe and clear, listeners
// that change Shared state, and listeners that change the event itself
// during an emit.
import std.actions;

struct Health {
    int hp = 100;
    List<str> log = List<str>();
}

struct Hit {
    str source;
    int damage;
}

fn main() {
    // subscribe gives ids in order; emit calls listeners in that order
    var changed = actions.Event<int>.new();
    print("empty: {changed.isEmpty()} {changed.len()}");
    let a = ref changed.subscribe(v => print("a got {v}"));
    let b = ref changed.subscribe(v => print("b got {v * 2}"));
    print("ids: {a} {b}, len {changed.len()}");
    changed.emit(21);

    // unsubscribe removes one listener; a second time finds nothing
    print("unsubscribe a: {ref changed.unsubscribe(a)}, again: {ref changed.unsubscribe(a)}");
    print("has a: {changed.has(a)}, has b: {changed.has(b)}");
    changed.emit(5);

    // a struct payload and listeners that change state through a Shared handle
    var health = new Health {};
    var hits = actions.Event<Hit>.new();
    ref hits.subscribe((view Hit h) => {
        health.hp -= h.damage;
        ref health.log.push("{h.source} -{h.damage}");
    });
    ref hits.subscribe((view Hit h) => { if health.hp <= 0 { ref health.log.push("dead"); } });
    hits.emit(Hit { source: "goblin", damage: 30 });
    hits.emit(Hit { source: "ogre", damage: 80 });
    print("hp {health.hp}, log {health.log}");

    // a listener that unsubscribes itself and subscribes another during an
    // emit: the emit in progress calls the listeners it started with
    var ticks = new actions.Event<int> {};
    let once = ref ticks.subscribe((view int n) => print("first tick only {n}"));
    let handle = ticks;
    ref ticks.subscribe((view int n) => {
        var t = handle;
        if n == 1 {
            ref t.unsubscribe(once);
            ref t.subscribe((view int m) => print("late listener {m}"));
        }
        print("tick {n}");
    });
    ticks.emit(1);
    ticks.emit(2);
    print("listeners after: {ticks.len()}");

    // clear drops them all; ids keep counting
    ref changed.clear();
    changed.emit(99);
    let c = ref changed.subscribe(v => print("c got {v}"));
    print("after clear: len {changed.len()}, next id {c}");
    changed.emit(7);
}
