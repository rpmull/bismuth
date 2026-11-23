// The connection's streams: opening them (this side's within the peer's
// limits, the peer's implicitly by number), STREAM, RESET_STREAM,
// STOP_SENDING and MAX_STREAM_DATA frames, and the reads and writes of
// the application with flow control credit given back as it reads.

impl Core {
    // newStream creates stream id's state with its initial limits.
    fn newStream(ref self, int id) : *Strm unsafe {
        let localId = isServerId(id) == self.server;
        let uni = isUniId(id);
        var s = Strm { id: id, canSend: !uni || localId, canRecv: !uni || !localId };
        if s.canSend {
            s.sendMax = uni ? self.peer.initialMaxStreamDataUni
                : (localId ? self.peer.initialMaxStreamDataBidiRemote : self.peer.initialMaxStreamDataBidiLocal);
        }
        if s.canRecv {
            s.recvMax = uni ? self.local.initialMaxStreamDataUni
                : (localId ? self.local.initialMaxStreamDataBidiLocal : self.local.initialMaxStreamDataBidiRemote);
            s.recvWindow = s.recvMax;
        }
        let p = mem.alloc<Strm>(1);
        mem.write(p, 0, s);
        ref self.streams.set(id, p);
        p
    }

    // openStream opens a stream of this side's; -1 when the peer's limit
    // allows no more now.
    fn openStream(ref self, bool bidi) : int unsafe {
        if !self.hsComplete || self.state != ST_ESTABLISHED { return -1; }
        let n = bidi ? self.nextBidi : self.nextUni;
        if n >= (bidi ? self.peerMaxBidi : self.peerMaxUni) { return -1; }
        let id = (n << 2) | (bidi ? 0 : 2) | (self.server ? 1 : 0);
        if bidi { self.nextBidi += 1; } else { self.nextUni += 1; }
        let st = ref self.newStream(id);
        st[0].opened = true;
        id
    }

    // streamFor finds the stream a frame is about, opening the peer's
    // streams up to its number; null for a stream already closed.
    fn streamFor(ref self, int id, int frame) : *Strm ! ConnError unsafe {
        let found = self.streams.get(id);
        if found != null { return found; }
        let uni = isUniId(id);
        let idx = id >> 2;
        if isServerId(id) == self.server {
            if idx >= (uni ? self.nextUni : self.nextBidi) { return connErr(STREAM_STATE_ERROR, frame, "stream {id} was not opened"); }
            return mem.null<Strm>();
        }
        let count = uni ? self.peerUni : self.peerBidi;
        if idx < count { return mem.null<Strm>(); }
        if idx >= (uni ? self.localMaxUni : self.localMaxBidi) { return connErr(STREAM_LIMIT_ERROR, frame, "stream {id} is over the limit"); }
        var k = count;
        while k <= idx {
            let sid = (k << 2) | (id & 3);
            ref self.newStream(sid);
            if uni { ref self.acceptUni.push(sid); } else { ref self.acceptBidi.push(sid); }
            k += 1;
        }
        if uni { self.peerUni = idx + 1; } else { self.peerBidi = idx + 1; }
        self.streams.get(id) ?? mem.null<Strm>()
    }

    fn recvStream(ref self, int id, int off, *u8 data, int len, bool fin) : void ! ConnError unsafe {
        let st = ref self.streamFor(id, FT_STREAM)?;
        if mem.isNull(st) { return; }
        if !st[0].canRecv { return connErr(STREAM_STATE_ERROR, FT_STREAM, "STREAM on send-only stream {id}"); }
        let end = off + len;
        if st[0].finalSize >= 0 && (end > st[0].finalSize || (fin && end != st[0].finalSize)) {
            return connErr(FINAL_SIZE_ERROR, FT_STREAM, "data past the final size of stream {id}");
        }
        if fin {
            if end < st[0].recvHighest { return connErr(FINAL_SIZE_ERROR, FT_STREAM, "a final size below data received on stream {id}"); }
            st[0].finalSize = end;
        }
        if end > st[0].recvMax { return connErr(FLOW_CONTROL_ERROR, FT_STREAM, "stream {id} over its flow control limit"); }
        if end > st[0].recvHighest {
            let delta = end - st[0].recvHighest;
            self.dataRecv += delta;
            if self.dataRecv > self.localMaxData { return connErr(FLOW_CONTROL_ERROR, FT_STREAM, "over the connection's flow control limit"); }
            st[0].recvHighest = end;
            // data for a reader that stopped, or a reset stream, is dropped:
            // its credit comes back at once
            if st[0].peerResetCode >= 0 || st[0].stopSendingCode >= 0 { ref self.creditConn(delta); }
        }
        if st[0].peerResetCode >= 0 || st[0].stopSendingCode >= 0 { return; }
        ref st[0].reasm.add(off, data, len, ref st[0].rbuf);
    }

    fn recvReset(ref self, int id, int code, int size) : void ! ConnError unsafe {
        let st = ref self.streamFor(id, FT_RESET_STREAM)?;
        if mem.isNull(st) { return; }
        if !st[0].canRecv { return connErr(STREAM_STATE_ERROR, FT_RESET_STREAM, "RESET_STREAM on send-only stream {id}"); }
        if (st[0].finalSize >= 0 && size != st[0].finalSize) || size < st[0].recvHighest {
            return connErr(FINAL_SIZE_ERROR, FT_RESET_STREAM, "RESET_STREAM changes the final size of stream {id}");
        }
        if size > st[0].recvMax { return connErr(FLOW_CONTROL_ERROR, FT_RESET_STREAM, "stream {id} over its flow control limit"); }
        if st[0].peerResetCode >= 0 { return; }
        let delta = size - st[0].recvHighest;
        self.dataRecv += delta;
        if self.dataRecv > self.localMaxData { return connErr(FLOW_CONTROL_ERROR, FT_RESET_STREAM, "over the connection's flow control limit"); }
        st[0].recvHighest = size;
        st[0].finalSize = size;
        st[0].peerResetCode = code;
        // what was never read is given back to the connection's window
        ref self.creditConn(size - st[0].readOff);
        st[0].readOff = size;
        ref st[0].rbuf.clear();
        st[0].reasm = Reasm {};
    }

    fn recvStopSending(ref self, int id, int code) : void ! ConnError unsafe {
        let st = ref self.streamFor(id, FT_STOP_SENDING)?;
        if mem.isNull(st) { return; }
        if !st[0].canSend { return connErr(STREAM_STATE_ERROR, FT_STOP_SENDING, "STOP_SENDING on receive-only stream {id}"); }
        if st[0].stopCode >= 0 { return; }
        st[0].stopCode = code;
        // answered with RESET_STREAM (RFC 9000 3.5)
        ref self.resetStream(id, code);
    }

    fn recvMaxStreamData(ref self, int id, int v) : void ! ConnError unsafe {
        let st = ref self.streamFor(id, FT_MAX_STREAM_DATA)?;
        if mem.isNull(st) { return; }
        if !st[0].canSend { return connErr(STREAM_STATE_ERROR, FT_MAX_STREAM_DATA, "MAX_STREAM_DATA on receive-only stream {id}"); }
        if v > st[0].sendMax {
            st[0].sendMax = v;
            ref self.queueStream(id, st);
        }
    }

    // setMaxData takes a larger MAX_DATA: streams blocked on it can go on.
    fn setMaxData(ref self, int v) unsafe {
        if v <= self.maxData { return; }
        self.maxData = v;
        for id, st in self.streams { ref self.queueStream(id, st); }
    }

    // queueStream puts a stream with something to send in the round robin.
    fn queueStream(ref self, int id, *Strm st) unsafe {
        if st[0].queued || !st[0].hasData() || self.state != ST_ESTABLISHED { return; }
        st[0].queued = true;
        ref self.sendable.push(id);
    }

    // creditConn gives back n bytes of the connection's receive window.
    fn creditConn(ref self, int n) {
        self.dataRead += n;
        let w = self.opts.connectionWindow;
        if self.localMaxData - self.dataRead < w / 2 {
            self.localMaxData = self.dataRead + w;
            self.maxDataPending = true;
        }
    }

    // maybeRemoveStream forgets a stream both of whose sides are done;
    // the peer may then open another in its place.
    fn maybeRemoveStream(ref self, int id) unsafe {
        let st = self.streams.get(id);
        if st == null || !st[0].sendDone() || !st[0].recvDone() || st[0].resetPending || st[0].queued { return; }
        if st[0].handles > 0 { return; }
        ref self.streams.remove(id);
        mem.drop(st, 0);
        mem.free(st);
        if isServerId(id) != self.server {
            if isUniId(id) {
                self.closedPeerUni += 1;
                self.localMaxUni = self.opts.maxStreamsUni + self.closedPeerUni;
                self.maxStreamsUniPending = true;
            } else {
                self.closedPeerBidi += 1;
                self.localMaxBidi = self.opts.maxStreamsBidi + self.closedPeerBidi;
                self.maxStreamsBidiPending = true;
            }
        }
    }

    // ---------------------------------------------------------------- the application's side

    // streamWrite buffers up to n bytes for stream id and returns how many
    // it took (0: the buffer is full, wait).
    fn streamWrite(ref self, int id, *u8 p, int n) : int ! QuicError unsafe {
        if self.state != ST_ESTABLISHED { return self.endError(); }
        let st = self.streams.get(id);
        if st == null || !st[0].canSend || st[0].fin { return QuicError.Closed; }
        if st[0].stopCode >= 0 { return QuicError.StopSending(st[0].stopCode); }
        if st[0].resetCode >= 0 { return QuicError.Closed; }
        let room = self.opts.sendBuffer - st[0].sendBuf.len();
        if room <= 0 { return 0; }
        let k = min(room, n);
        ref st[0].sendBuf.push(p, k);
        ref self.queueStream(id, st);
        k
    }

    // streamFinish marks the end of what stream id sends.
    fn streamFinish(ref self, int id) : void ! QuicError unsafe {
        if self.state != ST_ESTABLISHED { return self.endError(); }
        let st = self.streams.get(id);
        if st == null || !st[0].canSend { return QuicError.Closed; }
        if st[0].stopCode >= 0 { return QuicError.StopSending(st[0].stopCode); }
        if st[0].fin || st[0].resetCode >= 0 { return; }
        st[0].fin = true;
        ref self.queueStream(id, st);
    }

    // streamFlushed: everything written to stream id was acknowledged
    // (or the stream ended otherwise).
    fn streamFlushed(view self, int id) : bool unsafe {
        let st = self.streams.get(id);
        if st == null { return true; }
        st[0].sendBuf.len() == 0 && (!st[0].fin || st[0].finAcked) || st[0].resetCode >= 0
    }

    // resetStream abandons sending on stream id (RESET_STREAM).
    fn resetStream(ref self, int id, int code) unsafe {
        let st = self.streams.get(id);
        if st == null || !st[0].canSend || st[0].resetCode >= 0 || st[0].finAcked { return; }
        st[0].resetCode = code;
        st[0].resetPending = true;
        ref st[0].sendBuf.clear();
        st[0].sendBase = st[0].sendNext;
        ref st[0].retx.clear();
        ref self.ctlPending.push(id);
    }

    // stopStream asks the peer to stop sending on stream id (STOP_SENDING);
    // what arrives is dropped.
    fn stopStream(ref self, int id, int code) unsafe {
        let st = self.streams.get(id);
        if st == null || !st[0].canRecv || st[0].stopSendingCode >= 0 || st[0].readDone { return; }
        st[0].stopSendingCode = code;
        if st[0].finalSize < 0 || st[0].recvHighest < st[0].finalSize {
            st[0].stopPending = true;
            ref self.ctlPending.push(id);
        }
        let unread = st[0].rbuf.len() + st[0].reasm.held();
        ref self.creditConn(st[0].recvHighest - st[0].readOff);
        st[0].readOff = st[0].recvHighest;
        ref st[0].rbuf.clear();
        st[0].reasm = Reasm { next: st[0].recvHighest };
        st[0].readDone = true;
        ref self.maybeRemoveStream(id);
    }

    // streamRead copies up to n bytes of stream id into p: the count, 0 at
    // the end of the stream, -1 when nothing can be read yet.
    fn streamRead(ref self, int id, *u8 p, int n) : int ! QuicError unsafe {
        let st = self.streams.get(id);
        if st == null { return 0; }
        if !st[0].canRecv { return QuicError.Closed; }
        if st[0].peerResetCode >= 0 {
            st[0].readDone = true;
            let code = st[0].peerResetCode;
            ref self.maybeRemoveStream(id);
            return QuicError.StreamReset(code);
        }
        let avail = st[0].rbuf.len();
        if avail == 0 {
            if st[0].finalSize >= 0 && st[0].readOff >= st[0].finalSize {
                st[0].readDone = true;
                ref self.maybeRemoveStream(id);
                return 0;
            }
            if st[0].stopSendingCode >= 0 { return 0; }
            if self.state != ST_ESTABLISHED { return self.endError(); }
            return -1;
        }
        let k = min(avail, n);
        st[0].rbuf.copyOut(0, p, k);
        ref st[0].rbuf.consume(k);
        st[0].readOff += k;
        ref self.creditConn(k);
        // more credit for the stream once half its window is used
        if st[0].finalSize < 0 && st[0].recvMax - st[0].readOff < st[0].recvWindow / 2 {
            st[0].recvMax = st[0].readOff + st[0].recvWindow;
            if !st[0].maxDataPending {
                st[0].maxDataPending = true;
                ref self.ctlPending.push(id);
            }
        }
        k
    }

    // endError is the error a call gets on a connection that ended.
    fn endError(view self) : QuicError {
        let e = self.err;
        if e != null { return e; }
        if self.state == ST_HANDSHAKE { return QuicError.Io("the connection is not established yet"); }
        QuicError.Closed
    }

    // checkDatagram: a datagram of n bytes may be queued now.
    fn checkDatagram(view self, int n) : void ! QuicError {
        if self.state != ST_ESTABLISHED { return self.endError(); }
        if self.peer.maxDatagramFrameSize < 0 { return QuicError.Unsupported("DATAGRAM frames"); }
        if n + 1 + varintLen(n) > self.peer.maxDatagramFrameSize || n > self.maxDatagramPayload() { return QuicError.TooLarge; }
    }

    // datagramRoom: a datagram of n bytes fits the send queue without
    // dropping any (an empty queue takes any one).
    fn datagramRoom(view self, int n) : bool { self.dgOut.len() == 0 || self.dgOut.bytes + n <= self.opts.datagramSendBuffer }

    // queueDatagram queues head then body as one unreliable datagram (RFC
    // 9221), copied once; checkDatagram passed. A sender that outruns the
    // path loses the oldest, as UDP would.
    fn queueDatagram(ref self, *u8 head, int hn, *u8 body, int bn) unsafe {
        while !self.datagramRoom(hn + bn) {
            let gone = ref self.dgOut.pop();
            self.dgSendDropped += 1;
        }
        let n = hn + bn;
        let p = mem.alloc<u8>(max(n, 1));
        if hn > 0 { core.memcpy(p, head, hn); }
        if bn > 0 { core.memcpy(mem.offset(p, hn), body, bn); }
        ref self.dgOut.push(List<u8>.fromRaw(p, n, max(n, 1)));
    }

    // maxDatagramPayload is the largest datagram that fits one packet now.
    fn maxDatagramPayload(view self) : int {
        let room = self.mds - self.headerLen(LEVEL_APP, 4) - TAG_LEN - 1 - 2;
        if self.havePeerParams && self.peer.maxDatagramFrameSize >= 0 { return min(room, self.peer.maxDatagramFrameSize - 3); }
        room
    }
}
