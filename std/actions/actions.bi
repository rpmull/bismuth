// std.actions: subscribable actions, a lightweight signal type for game
// scripts and programs (an observer list, as C# events or a Rust
// Vec<(u64, Box<dyn Fn(&T)>)>). An Action is usually a field of the struct
// that raises it:
//
//     struct Enemy {
//         actions.Action<int> damaged = {};
//     }
//
//     var orc = Enemy {};
//     let id = ref orc.damaged.subscribe(dmg => print("took {dmg}"));
//     orc.damaged.emit(12);          // "took 12"
//     ref orc.damaged.unsubscribe(id);
//
// Listeners are fn(view T) values. A listener is kept after the call that
// subscribes it, so it may not capture a local of a block the action outlives
// (the compiler rejects that): capture Shared handles or values instead, or
// keep the state its listeners change in a Shared.

// One subscription: its id and the function emit calls.
struct Listener<T> {
    u64 id;
    fn(view T) f;
}

// An action raising a T: listeners subscribe, emit calls each one with the
// value. As a field, `actions.Action<T> name = {};` starts it empty.
struct Action<T> {
    priv List<Listener<T>> listeners = List<Listener<T>>();
    priv u64 nextId = 0;
}

impl<T> Action<T> {
    // An action with no listeners (as `Action<T> {}`).
    fn new() : Action<T> { Action<T> {} }

    // Adds a listener, called by every later emit; returns its id for
    // unsubscribe. Ids start at 0 and are never reused by this action.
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
    // or unsubscribes during the emit (through a Shared handle to the action
    // or its owner) changes the next emit, not this one.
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
