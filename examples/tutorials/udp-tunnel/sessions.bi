// sessions.bi: which local client owns which session id, on the entry
// side. Plain data and functions: no sockets, no clock. The caller passes
// the time in, so a test can drive it with made-up times.

import std.net;

struct Session {
    u16 id;
    net.Addr client;
    int lastSeenMs;
}

struct Sessions {
    Map<net.Addr, u16> byClient = Map<net.Addr, u16>();
    Map<u16, Session> byId = Map<u16, Session>();
    u16 nextId = 1;
    int idleMs = 30000;
}

impl Sessions {
    fn new(int idleMs) : Sessions { Sessions { idleMs: idleMs } }

    // open returns the client's session id, making one for a new client.
    fn open(ref self, view net.Addr client, int nowMs) : u16 {
        let known = self.byClient.get(client);
        if known != null {
            ref self.touch(known, nowMs);
            return known;
        }
        let id = self.nextId;
        self.nextId = self.nextId == u16.max ? 1 : self.nextId + 1;
        ref self.byClient.set(client, id);
        ref self.byId.set(id, Session { id: id, client: client, lastSeenMs: nowMs });
        id
    }

    fn touch(ref self, u16 id, int nowMs) {
        let s = self.byId.get(id);
        if s != null {
            ref self.byId.set(id, Session { id: id, client: s.client, lastSeenMs: nowMs });
        }
    }

    fn clientOf(view self, u16 id) : net.Addr? {
        self.byId.get(id)?.client
    }

    // expire forgets every session idle for longer than idleMs and
    // returns their ids, so the caller can tell the other end.
    fn expire(ref self, int nowMs) : List<u16> {
        var List<u16> gone = [];
        for id, s in self.byId {
            if nowMs - s.lastSeenMs > self.idleMs { ref gone.push(id); }
        }
        for id in gone { ref self.close(id); }   // not inside the loop above
        gone
    }

    fn close(ref self, u16 id) {
        let s = self.byId.get(id);
        if s == null { return; }
        ref self.byClient.remove(s.client);
        ref self.byId.remove(id);
    }

    fn len(view self) : int { self.byId.len() }
}
