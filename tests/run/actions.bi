// std.actions: an Action<T> field subscribed to as s.action.subscribe(...),
// emit order, unsubscribe and clear, listeners that change Shared state,
// and listeners that change the action during an emit.
import std.actions;

struct Hit {
    str source;
    int damage;
}

// the usual shape: the struct that raises an action holds it as a field
struct Enemy {
    str name;
    int hp = 100;
    actions.Action<Hit> damaged = {};
    actions.Action<str> died = {};

    fn takeHit(ref self, Hit h) {
        if self.hp <= 0 { return; }
        self.hp -= h.damage;
        self.damaged.emit(h);
        if self.hp <= 0 { self.died.emit(self.name); }
    }
}

struct Log {
    List<str> lines = List<str>();
}

fn main() {
    // subscribe gives ids in order; emit calls listeners in that order
    var orc = Enemy { name: "orc" };
    print("empty: {orc.damaged.isEmpty()} {orc.damaged.len()}");
    var log = new Log {};
    let a = ref orc.damaged.subscribe(h => { ref log.lines.push("a: {h.source} -{h.damage}"); });
    let b = ref orc.damaged.subscribe(h => { ref log.lines.push("b: {h.damage * 2}"); });
    ref orc.died.subscribe(name => { ref log.lines.push("{name} died"); });
    print("ids: {a} {b}, len {orc.damaged.len()}");
    ref orc.takeHit(Hit { source: "sword", damage: 30 });

    // unsubscribe removes one listener; a second time finds nothing
    print("unsubscribe a: {ref orc.damaged.unsubscribe(a)}, again: {ref orc.damaged.unsubscribe(a)}");
    print("has a: {orc.damaged.has(a)}, has b: {orc.damaged.has(b)}");
    ref orc.takeHit(Hit { source: "axe", damage: 80 });
    ref orc.takeHit(Hit { source: "axe", damage: 5 });
    print("hp {orc.hp}, log {log.lines}");

    // a listener that unsubscribes itself and subscribes another during an
    // emit, through a Shared owner: the emit in progress calls the listeners
    // it started with
    var boss = new Enemy { name: "boss", hp: 1000 };
    let once = ref boss.damaged.subscribe(h => print("first hit only: {h.damage}"));
    let owner = boss;
    ref boss.damaged.subscribe(h => {
        var o = owner;
        if h.damage == 1 {
            ref o.damaged.unsubscribe(once);
            ref o.damaged.subscribe((view Hit later) => print("late listener: {later.damage}"));
        }
        print("hit {h.damage}");
    });
    ref boss.takeHit(Hit { source: "a", damage: 1 });
    ref boss.takeHit(Hit { source: "b", damage: 2 });
    print("listeners after: {boss.damaged.len()}");

    // clear drops them all; ids keep counting; new() is the same as {}
    ref orc.damaged.clear();
    orc.damaged.emit(Hit { source: "-", damage: 0 });
    let c = ref orc.damaged.subscribe(h => print("c: {h.source}"));
    print("after clear: len {orc.damaged.len()}, next id {c}");
    orc.damaged.emit(Hit { source: "bow", damage: 3 });
    var plain = actions.Action<int>.new();
    ref plain.subscribe(n => print("plain {n}"));
    plain.emit(7);
}
