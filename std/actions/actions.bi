// std.actions: subscribable events, a lightweight signal type for game
// scripts and programs (an observer list, as C# events or a Rust
// Vec<(u64, Box<dyn Fn(&T)>)>).
//
//     var hit = actions.Event<int>.new();
//     let id = ref hit.subscribe(dmg => print("took {dmg}"));
//     hit.emit(12);                  // "took 12"
//     ref hit.unsubscribe(id);
//
// Listeners are fn(view T) values. A listener is kept after the call that
// subscribes it, so it may not capture a local of a block the event outlives
// (the compiler rejects that): capture Shared handles or values instead, or
// keep the event in a Shared beside the state its listeners change.

// One subscription: its id and the function emit calls.
struct Listener<T> {
    u64 id;
    fn(view T) f;
}

// An event of T: listeners subscribe, emit calls each one with the value.
struct Event<T> {
    priv List<Listener<T>> listeners = List<Listener<T>>();
    priv u64 nextId = 0;
}

impl<T> Event<T> {
    // An event with no listeners.
    fn new() : Event<T> { Event<T> {} }

    // Adds a listener, called by every later emit; returns its id for
    // unsubscribe. Ids start at 0 and are never reused by this event.
    fn subscribe(ref self, fn(view T) listener) : u64 {
        let id = self.nextId;
        self.nextId += 1;
        ref self.listeners.push(Listener<T> { id: id, f: listener });
        id
    }

    // Removes the listener with this id; false when there is none (already
    // removed, cleared, or never given out).
    fn unsubscribe(ref self, u64 id) : bool {
        let i = self.listeners.findIndex(l => l.id == id);
        if i == null { return false; }
        ref self.listeners.remove(i);
        true
    }

    // Calls every listener with value, in the order they subscribed. The
    // listeners are those subscribed when emit starts: one that subscribes
    // or unsubscribes during the emit (through a Shared handle to the event)
    // changes the next emit, not this one.
    fn emit(view self, view T value) {
        if self.listeners.len() == 0 { return; }
        let current = self.listeners.clone();
        for l in current { l.f(value); }
    }

    // Whether the listener with this id is subscribed.
    fn has(view self, u64 id) : bool { self.listeners.any(l => l.id == id) }

    // The number of listeners.
    fn len(view self) : int { self.listeners.len() }

    fn isEmpty(view self) : bool { self.listeners.len() == 0 }

    // Removes every listener; ids given out stay unused.
    fn clear(ref self) { ref self.listeners.clear(); }
}
