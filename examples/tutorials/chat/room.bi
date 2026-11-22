// room.bi: the chat room's rules. It decides who hears what and returns
// the decisions as a list of deliveries; it never touches a socket or a
// channel. The server carries the deliveries out.

import proto;

struct Delivery {
    int to;                   // a connection id
    proto.ToClient msg;
}

struct Room {
    Map<int, str> names = Map<int, str>();     // every connection; "" until it picks a name
}

impl Room {
    fn connect(ref self, int id) { ref self.names.set(id, ""); }

    fn online(view self) : int { self.names.values().countWhere(n => !n.isEmpty()) }

    fn taken(view self, str name) : bool { self.names.values().contains(name) }

    // everyone lists a message for every named connection.
    fn everyone(view self, proto.ToClient msg) : List<Delivery> {
        var List<Delivery> out = [];
        for id, name in self.names {
            if !name.isEmpty() { ref out.push(Delivery { to: id, msg: msg }); }
        }
        out
    }

    fn handle(ref self, int id, proto.ToServer msg) : List<Delivery> {
        let me = self.names.get(id) ?? "";
        match msg {
            Nick(name) => {
                if !proto.validName(name) {
                    return [Delivery { to: id, msg: proto.ToClient.Problem("names are 1 to 16 letters, digits, _ or -") }];
                }
                if self.taken(name) {
                    return [Delivery { to: id, msg: proto.ToClient.Problem("{name} is taken") }];
                }
                let others = self.everyone(proto.ToClient.Joined(name));
                ref self.names.set(id, name);
                if me.isEmpty() {
                    var out = others;
                    ref out.push(Delivery { to: id, msg: proto.ToClient.Welcome(name, self.online()) });
                    return out;
                }
                self.everyone(proto.ToClient.Renamed(me, name))
            },
            Say(text) => {
                if me.isEmpty() {
                    return [Delivery { to: id, msg: proto.ToClient.Problem("pick a name first: NICK <name>") }];
                }
                self.everyone(proto.ToClient.Msg(me, text))
            },
            Quit => ref self.disconnect(id),
        }
    }

    fn disconnect(ref self, int id) : List<Delivery> {
        let me = self.names.get(id);
        if me == null { return []; }                 // already gone
        ref self.names.remove(id);
        if me.isEmpty() { return []; }
        self.everyone(proto.ToClient.Left(me))
    }
}
