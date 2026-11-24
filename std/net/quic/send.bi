// Building datagrams: which frames go in each level's packet (ACKs,
// control frames, CRYPTO, DATAGRAM and STREAM data, PING), the packet
// headers and their protection, coalescing levels in one datagram,
// padding datagrams that carry Initial packets, and the path MTU probe.

const MTU_PROBE_SIZE = 1452;
const KEY_UPDATE_AFTER = 4194304;   // packets per key phase, well inside AES-GCM's limit

// Deferred is a 1-RTT packet framed but not yet sealed: its header and
// payload at off in the datagram, as Keys.seal takes them.
struct Deferred {
    int off;
    int hdrLen;
    int pnLen;
    int pn;
    int n;
}

// Plan is one packet being put together.
struct Plan {
    int level;
    int pn;
    int pnLen;
    int hdrLen;
    tls.Buf payload = tls.Buf.new();
    List<Sent> frames = List<Sent>();
    bool ae = false;
    bool mtuProbe = false;
}

impl Core {
    // pollDatagram writes the next datagram to send into out; false when
    // there is nothing to send now.
    fn pollDatagram(ref self, int now, ref tls.Buf out) : bool unsafe {
        ref out.clear();
        if self.state == ST_CLOSED || self.state == ST_DRAINING { return false; }
        if self.state == ST_CLOSING {
            if !self.closePending { return false; }
            self.closePending = false;
            ref self.buildClose(now, ref out);
            return out.len() > 0;
        }
        if self.keyUpdateDue() { ref self.startKeyUpdate(now); }
        ref self.ccSync();
        ref self.paceRefill(now);
        if ref self.wantMtuProbe() {
            ref self.buildMtuProbe(now, ref out);
            return true;
        }
        var budget = self.mds;
        if self.server && !self.addrValidated {
            budget = min(budget, 3 * self.bytesIn - self.bytesOut);
            if budget < 64 { return false; }
        }
        var plans = List<Plan>();
        var used = 0;
        var hasInitial = false;
        var initialAe = false;
        self.ccBlocked = false;
        for level in 0..3 {
            if !self.canSendAt(level) { continue; }
            var pl = ref self.plan(level, budget - used, now);
            if pl.payload.len() == 0 { continue; }
            used += pl.hdrLen + pl.payload.len() + TAG_LEN;
            if level == LEVEL_INITIAL {
                hasInitial = true;
                initialAe = pl.ae;
            }
            ref plans.push(mem.take(pl));
        }
        if plans.len() == 0 {
            // as quinn's: the sender ran out of data, not out of window
            self.appLimited = !self.ccBlocked;
            return false;
        }
        self.appLimited = false;
        // a datagram with an Initial packet is padded to 1200 bytes (RFC 9000 14.1)
        if hasInitial && (!self.server || initialAe) && used < MIN_INITIAL_SIZE {
            let pad = min(MIN_INITIAL_SIZE, budget) - used;
            let last = plans.slot(plans.len() - 1);
            for i in 0..pad { ref last[0].payload.put8(0); }
        }
        var sentHandshake = false;
        for i in 0..plans.len() {
            ref self.seal(plans.slot(i), now, ref out);
            if plans[i].level == LEVEL_HANDSHAKE { sentHandshake = true; }
        }
        // a client is done with Initial keys once it sends a Handshake packet
        if sentHandshake && !self.server { ref self.discardSpace(LEVEL_INITIAL); }
        if !self.addrValidated { self.bytesOut += out.len(); }
        self.bytesSentTotal += out.len();
        true
    }

    fn canSendAt(view self, int level) : bool unsafe {
        let sp = self.spaces.slot(level);
        !sp[0].discarded && sp[0].tx.ready()
    }

    fn keyUpdateDue(view self) : bool { self.phasePackets >= KEY_UPDATE_AFTER && self.canUpdateKeys() }

    // canAe: congestion control (and for 1-RTT packets the pacer) lets an
    // ack-eliciting packet go at level. The default pacer lets one go
    // whenever nothing is in flight; a controller's own pacing rate holds
    // strictly.
    fn canAe(view self, int level) : bool unsafe {
        let sp = self.spaces.slot(level);
        if sp[0].probes > 0 { return true; }
        self.inFlight + self.mds <= self.cwnd && (level != LEVEL_APP || self.paceTokens >= self.mds || (self.inFlight == 0 && self.paceRate == 0))
    }

    // headerLen is the header size of a packet at level with pnLen bytes
    // of packet number.
    fn headerLen(view self, int level, int pnLen) : int {
        if level == LEVEL_APP { return 1 + self.dcid.len() + pnLen; }
        var n = 1 + 4 + 1 + self.dcid.len() + 1 + self.scid.len() + 2 + pnLen;
        if level == LEVEL_INITIAL { n += varintLen(self.token.len()) + self.token.len(); }
        n
    }

    // plan chooses the frames of the next packet at level, with room bytes
    // of the datagram left.
    fn plan(ref self, int level, int room, int now) : Plan unsafe {
        let sp = self.spaces.slot(level);
        let pnLen = pnLength(sp[0].nextPn, sp[0].largestAcked);
        var pl = Plan { level: level, pn: sp[0].nextPn, pnLen: pnLen, hdrLen: self.headerLen(level, pnLen) };
        let avail = room - pl.hdrLen - TAG_LEN;
        if avail < 16 { return pl; }
        let ae = self.canAe(level);
        let pending = ref self.hasPending(level);
        let more = ae && pending;
        if !ae && pending {
            self.ccBlocked = true;
            // only the pacer holds it back: come back when it allows
            if level == LEVEL_APP && self.inFlight + self.mds <= self.cwnd { self.paceAt = now + self.paceWait(); }
        }
        if sp[0].ackNow || (sp[0].unacked > 0 && more) || (level == LEVEL_APP && sp[0].ackDeadline != 0 && more) {
            ref self.writeAck(level, ref pl.payload, avail, now);
        }
        if ae {
            if level == LEVEL_APP { ref self.writeControl(ref pl, avail); }
            ref self.writeCrypto(level, ref pl, avail);
            if level == LEVEL_APP && self.hsComplete {
                ref self.writeDatagrams(ref pl, avail);
                ref self.writeStreams(ref pl, avail);
            }
            if !pl.ae && (sp[0].probes > 0 || (level == LEVEL_APP && self.pingPending)) {
                ref pl.payload.put8(FT_PING);
                ref pl.frames.push(Sent.Ping);
                pl.ae = true;
                if level == LEVEL_APP { self.pingPending = false; }
            }
        }
        // header protection samples 16 bytes from 4 past the packet number
        while pl.payload.len() > 0 && pl.payload.len() + pnLen < 4 { ref pl.payload.put8(0); }
        pl
    }

    // hasPending: something besides an ACK waits to go at level.
    fn hasPending(ref self, int level) : bool unsafe {
        let sp = self.spaces.slot(level);
        if sp[0].cryptoPending() || sp[0].probes > 0 { return true; }
        if level != LEVEL_APP { return false; }
        if self.pingPending || self.handshakeDonePending || self.maxDataPending || self.maxStreamsBidiPending || self.maxStreamsUniPending { return true; }
        if self.newCidPending.len() > 0 || self.retirePending.len() > 0 || self.pathResponses.len() > 0 || self.ctlPending.len() > 0 { return true; }
        if !self.hsComplete { return false; }
        self.dgOut.len() > 0 || self.sendable.len() > 0
    }

    // writeAck appends an ACK frame for the space's received packets.
    fn writeAck(ref self, int level, ref tls.Buf b, int avail, int now) unsafe {
        let sp = self.spaces.slot(level);
        if sp[0].recvd.isEmpty() { return; }
        let n = sp[0].recvd.count();
        let largest = sp[0].recvd.max() - 1;
        let delay = level == LEVEL_APP ? ((now - sp[0].largestRecvTime) / 1000) >> self.local.ackDelayExponent : 0;
        let start = b.len();
        // as many ranges as fit, newest first
        let maxRanges = min(n, max(1, (avail - 40) / 16));
        ref b.put8(FT_ACK);
        putVarint(ref b, largest);
        putVarint(ref b, max(delay, 0));
        putVarint(ref b, maxRanges - 1);
        putVarint(ref b, largest - sp[0].recvd.lo(n - 1));
        var i = n - 2;
        var k = 1;
        while i >= 0 && k < maxRanges {
            putVarint(ref b, sp[0].recvd.lo(i + 1) - sp[0].recvd.hi(i) - 1);
            putVarint(ref b, sp[0].recvd.hi(i) - 1 - sp[0].recvd.lo(i));
            i -= 1;
            k += 1;
        }
        if b.len() > avail {
            ref b.truncate(start);
            return;
        }
        sp[0].ackNow = false;
        sp[0].unacked = 0;
        sp[0].ackDeadline = 0;
    }

    // writeControl appends the pending control frames of 1-RTT packets.
    fn writeControl(ref self, ref Plan pl, int avail) unsafe {
        if self.handshakeDonePending && pl.payload.len() + 1 <= avail {
            ref pl.payload.put8(FT_HANDSHAKE_DONE);
            ref pl.frames.push(Sent.HandshakeDone);
            self.handshakeDonePending = false;
            pl.ae = true;
        }
        while self.pathResponses.len() > 0 && pl.payload.len() + 9 <= avail {
            let d = ref self.pathResponses.remove(0);
            ref pl.payload.put8(FT_PATH_RESPONSE);
            ref pl.payload.bytes(d);
            pl.ae = true;
        }
        if self.maxDataPending && pl.payload.len() + 9 <= avail {
            ref pl.payload.put8(FT_MAX_DATA);
            putVarint(ref pl.payload, self.localMaxData);
            ref pl.frames.push(Sent.MaxData);
            self.maxDataPending = false;
            pl.ae = true;
        }
        if self.maxStreamsBidiPending && pl.payload.len() + 9 <= avail {
            ref pl.payload.put8(FT_MAX_STREAMS_BIDI);
            putVarint(ref pl.payload, self.localMaxBidi);
            ref pl.frames.push(Sent.MaxStreams(true));
            self.maxStreamsBidiPending = false;
            pl.ae = true;
        }
        if self.maxStreamsUniPending && pl.payload.len() + 9 <= avail {
            ref pl.payload.put8(FT_MAX_STREAMS_UNI);
            putVarint(ref pl.payload, self.localMaxUni);
            ref pl.frames.push(Sent.MaxStreams(false));
            self.maxStreamsUniPending = false;
            pl.ae = true;
        }
        while self.newCidPending.len() > 0 && pl.payload.len() + 1 + 8 + 8 + 1 + CID_LEN + 16 <= avail {
            let seq = ref self.newCidPending.remove(0);
            for c in self.ourCids {
                if c.seq != seq || c.retired { continue; }
                ref pl.payload.put8(FT_NEW_CONNECTION_ID);
                putVarint(ref pl.payload, seq);
                putVarint(ref pl.payload, 0);
                ref pl.payload.vec8(c.id);
                ref pl.payload.bytes(c.resetToken);
                ref pl.frames.push(Sent.NewCid(seq));
                pl.ae = true;
            }
        }
        while self.retirePending.len() > 0 && pl.payload.len() + 9 <= avail {
            let seq = ref self.retirePending.remove(0);
            ref pl.payload.put8(FT_RETIRE_CONNECTION_ID);
            putVarint(ref pl.payload, seq);
            ref pl.frames.push(Sent.RetireCid(seq));
            pl.ae = true;
        }
        // per-stream control: MAX_STREAM_DATA, RESET_STREAM, STOP_SENDING
        while self.ctlPending.len() > 0 && pl.payload.len() + 30 <= avail {
            let id = ref self.ctlPending.remove(0);
            let st = self.streams.get(id);
            if st == null { continue; }
            if st[0].maxDataPending {
                st[0].maxDataPending = false;
                ref pl.payload.put8(FT_MAX_STREAM_DATA);
                putVarint(ref pl.payload, id);
                putVarint(ref pl.payload, st[0].recvMax);
                ref pl.frames.push(Sent.MaxStreamData(id));
                pl.ae = true;
            }
            if st[0].resetPending {
                st[0].resetPending = false;
                ref pl.payload.put8(FT_RESET_STREAM);
                putVarint(ref pl.payload, id);
                putVarint(ref pl.payload, st[0].resetCode);
                putVarint(ref pl.payload, st[0].sendNext);
                ref pl.frames.push(Sent.Reset(id));
                pl.ae = true;
            }
            if st[0].stopPending {
                st[0].stopPending = false;
                ref pl.payload.put8(FT_STOP_SENDING);
                putVarint(ref pl.payload, id);
                putVarint(ref pl.payload, st[0].stopSendingCode);
                ref pl.frames.push(Sent.StopSending(id));
                pl.ae = true;
            }
        }
    }

    // writeCrypto appends CRYPTO frames: lost data first, then new.
    fn writeCrypto(ref self, int level, ref Plan pl, int avail) unsafe {
        let sp = self.spaces.slot(level);
        loop {
            let room = avail - pl.payload.len() - 1 - 8 - 2;
            if room < 16 { return; }
            var off = 0;
            var len = 0;
            var retx = false;
            if !sp[0].cryptoRetx.isEmpty() {
                off = sp[0].cryptoRetx.lo(0);
                len = min(sp[0].cryptoRetx.hi(0) - off, room);
                retx = true;
            } else if sp[0].cryptoNext < sp[0].cryptoOut.len() {
                off = sp[0].cryptoNext;
                len = min(sp[0].cryptoOut.len() - off, room);
            } else {
                return;
            }
            ref pl.payload.put8(FT_CRYPTO);
            putVarint(ref pl.payload, off);
            putVarint2(ref pl.payload, len);
            ref pl.payload.raw(mem.offset(sp[0].cryptoOut.data(), off), len);
            ref pl.frames.push(Sent.Crypto(off, len));
            pl.ae = true;
            if retx { ref sp[0].cryptoRetx.remove(off, off + len); } else { sp[0].cryptoNext += len; }
        }
    }

    // writeDatagrams appends queued DATAGRAM frames that fit.
    fn writeDatagrams(ref self, ref Plan pl, int avail) unsafe {
        while self.dgOut.len() > 0 {
            let n = self.dgOut.frontLen();
            let need = 1 + varintLen(n) + n;
            if pl.payload.len() + need > avail {
                // one that fits no packet is dropped; others wait for the next
                if need > self.mds - self.headerLen(LEVEL_APP, 4) - TAG_LEN {
                    let gone = ref self.dgOut.pop();
                    self.dgSendDropped += 1;
                    continue;
                }
                return;
            }
            let d = ref self.dgOut.pop();
            ref pl.payload.put8(FT_DATAGRAM_LEN);
            putVarint(ref pl.payload, n);
            ref pl.payload.bytes(d);
            pl.ae = true;
        }
    }

    // writeStreams appends STREAM frames, taking the streams with data in
    // turn: lost data first, then new data within flow control.
    fn writeStreams(ref self, ref Plan pl, int avail) unsafe {
        var tries = self.sendable.len();
        while tries > 0 && self.sendable.len() > 0 {
            tries -= 1;
            let room = avail - pl.payload.len() - 1 - 8 - 8 - 2;
            if room < 8 { return; }
            let id = ref self.sendable.remove(0);
            let st = self.streams.get(id);
            if st == null { continue; }
            st[0].queued = false;
            if !st[0].hasData() { continue; }
            var off = 0;
            var len = 0;
            var fin = false;
            var isNew = false;
            if !st[0].retx.isEmpty() {
                off = st[0].retx.lo(0);
                len = min(st[0].retx.hi(0) - off, room);
                ref st[0].retx.remove(off, off + len);
                fin = st[0].fin && off + len == st[0].sendBase + st[0].sendBuf.len() && (st[0].finRetx || !st[0].finSent);
            } else {
                off = st[0].sendNext;
                let fc = min(st[0].sendMax - off, self.maxData - self.dataSent);
                len = max(0, min(min(st[0].unsent(), room), fc));
                let end = off + len;
                fin = st[0].fin && end == st[0].sendBase + st[0].sendBuf.len() && (!st[0].finSent || st[0].finRetx);
                if len == 0 && !fin {
                    if st[0].finRetx && st[0].fin && st[0].unsent() == 0 {
                        fin = true;
                    } else {
                        // blocked by flow control: it is queued again when credit comes
                        continue;
                    }
                }
                isNew = true;
            }
            ref pl.payload.put8(FT_STREAM | (off > 0 ? 4 : 0) | 2 | (fin ? 1 : 0));
            putVarint(ref pl.payload, id);
            if off > 0 { putVarint(ref pl.payload, off); }
            putVarint2(ref pl.payload, len);
            if len > 0 {
                let q = ref pl.payload.grow(len);
                st[0].sendBuf.copyOut(off - st[0].sendBase, q, len);
            }
            ref pl.frames.push(Sent.Stream(id, off, len, fin));
            pl.ae = true;
            if isNew && off + len > st[0].sendNext {
                self.dataSent += off + len - st[0].sendNext;
                st[0].sendNext = off + len;
            }
            if fin {
                st[0].finSent = true;
                st[0].finRetx = false;
            }
            ref self.queueStream(id, st);
        }
    }

    // seal writes a planned packet to the datagram, protected, and records it.
    fn seal(ref self, *Plan pl, int now, ref tls.Buf out) unsafe {
        let level = pl[0].level;
        let sp = self.spaces.slot(level);
        let start = out.len();
        let pnLen = pl[0].pnLen;
        let plen = pl[0].payload.len();
        if level == LEVEL_APP {
            ref out.put8(0x40 | (self.keyPhase << 2) | (pnLen - 1));
            ref out.bytes(self.dcid);
        } else {
            let typ = level == LEVEL_INITIAL ? PT_INITIAL : PT_HANDSHAKE;
            ref out.put8(0xc0 | (typ << 4) | (pnLen - 1));
            ref out.put16(0);
            ref out.put16(QUIC_V1);
            ref out.vec8(self.dcid);
            ref out.vec8(self.scid);
            if level == LEVEL_INITIAL {
                putVarint(ref out, self.token.len());
                ref out.bytes(self.token);
            }
            putVarint2(ref out, pnLen + plen + TAG_LEN);
        }
        for i in 0..pnLen { ref out.put8(pl[0].pn >> (8 * (pnLen - 1 - i))); }
        let hdrLen = out.len() - start;
        ref out.buf(pl[0].payload);
        let tag = ref out.grow(TAG_LEN);
        if level == LEVEL_APP && self.deferGen == self.txGen {
            ref self.deferred.push(Deferred { off: start, hdrLen: hdrLen, pnLen: pnLen, pn: pl[0].pn, n: plen });
        } else {
            sp[0].tx.seal(mem.offset(out.data(), start), hdrLen, pnLen, pl[0].pn, plen);
        }
        let size = out.len() - start;
        let ae = pl[0].ae;
        // a path MTU probe counts in flight, as quinn's does, but is not
        // reported to onSent (quinn's on_sent skips it too); its
        // acknowledgement goes to onAck, its loss to no one (recovery.bi)
        let probe = pl[0].mtuProbe;
        let pn = pl[0].pn;
        ref sp[0].sent.push(SentPacket {
            pn: pn, time: now, size: size, ackEliciting: ae, inFlight: ae, mtuProbe: probe, frames: mem.take(pl[0].frames),
        });
        sp[0].nextPn += 1;
        self.packetsSent += 1;
        if level == LEVEL_APP { self.phasePackets += 1; }
        if ae {
            // RFC 9002 7: only a probe timeout's probes (7.5) may take
            // bytes in flight past the window; count any other packet
            // that does, which would be a sending bug
            if sp[0].probes == 0 && self.inFlight + size > self.cwnd { self.sentPastWindow += 1; }
            self.inFlight += size;
            if !probe { ref self.cc.onSent(time.Instant { nanos: now }, size, pn); }
            if level == LEVEL_APP { self.paceTokens -= size; }
            sp[0].aeInFlight += 1;
            sp[0].lastAckEliciting = now;
            self.lastSendAe = now;
            if sp[0].probes > 0 { sp[0].probes -= 1; }
            ref self.setLossTimer(now);
        }
    }

    // buildClose writes CONNECTION_CLOSE at every level the peer may be
    // reading (RFC 9000 10.2.3).
    fn buildClose(ref self, int now, ref tls.Buf out) unsafe {
        var plans = List<Plan>();
        var used = 0;
        var hasInitial = false;
        for level in 0..3 {
            if !self.canSendAt(level) { continue; }
            if self.hsConfirmed && level != LEVEL_APP { continue; }
            if level == LEVEL_APP && !self.hsComplete && self.spaces.slot(LEVEL_HANDSHAKE)[0].tx.ready() { continue; }
            let sp = self.spaces.slot(level);
            let pnLen = pnLength(sp[0].nextPn, sp[0].largestAcked);
            var pl = Plan { level: level, pn: sp[0].nextPn, pnLen: pnLen, hdrLen: self.headerLen(level, pnLen) };
            // application errors are not visible before 1-RTT (RFC 9000 10.2.3)
            if level == LEVEL_APP && self.closeApp {
                ref pl.payload.put8(FT_CONNECTION_CLOSE_APP);
                putVarint(ref pl.payload, self.closeCode);
                ref pl.payload.vec8(self.closeReason.bytes().asSlice().sub(0, min(self.closeReason.len(), 200)).toList());
            } else if level == LEVEL_APP {
                ref pl.payload.put8(FT_CONNECTION_CLOSE);
                putVarint(ref pl.payload, self.closeCode);
                putVarint(ref pl.payload, self.closeFrame);
                ref pl.payload.vec8(self.closeReason.bytes().asSlice().sub(0, min(self.closeReason.len(), 200)).toList());
            } else {
                ref pl.payload.put8(FT_CONNECTION_CLOSE);
                putVarint(ref pl.payload, self.closeApp ? APPLICATION_ERROR : self.closeCode);
                putVarint(ref pl.payload, 0);
                putVarint(ref pl.payload, 0);
            }
            while pl.payload.len() + pnLen < 4 { ref pl.payload.put8(0); }
            used += pl.hdrLen + pl.payload.len() + TAG_LEN;
            if level == LEVEL_INITIAL { hasInitial = true; }
            ref plans.push(mem.take(pl));
        }
        if plans.len() == 0 { return; }
        if hasInitial && !self.server && used < MIN_INITIAL_SIZE {
            let last = plans.slot(plans.len() - 1);
            for i in 0..MIN_INITIAL_SIZE - used { ref last[0].payload.put8(0); }
        }
        for i in 0..plans.len() { ref self.seal(plans.slot(i), now, ref out); }
    }

    // wantMtuProbe: the time has come to try a larger datagram.
    fn wantMtuProbe(ref self) : bool {
        self.opts.mtuDiscovery && self.hsConfirmed && self.state == ST_ESTABLISHED && self.mds < MTU_PROBE_SIZE
            && self.mtuProbePn < 0 && self.mtuProbes < 3 && self.havePeerParams && self.peer.maxUdpPayloadSize >= MTU_PROBE_SIZE
            && self.inFlight + MTU_PROBE_SIZE <= self.cwnd
    }

    // buildMtuProbe writes a datagram of MTU_PROBE_SIZE bytes: a PING,
    // padded. It counts in flight; its loss says nothing about congestion.
    fn buildMtuProbe(ref self, int now, ref tls.Buf out) unsafe {
        let sp = self.spaces.slot(LEVEL_APP);
        let pnLen = pnLength(sp[0].nextPn, sp[0].largestAcked);
        var pl = Plan { level: LEVEL_APP, pn: sp[0].nextPn, pnLen: pnLen, hdrLen: self.headerLen(LEVEL_APP, pnLen) };
        ref pl.payload.put8(FT_PING);
        while pl.hdrLen + pl.payload.len() + TAG_LEN < MTU_PROBE_SIZE { ref pl.payload.put8(0); }
        pl.ae = true;
        pl.mtuProbe = true;
        self.mtuProbePn = pl.pn;
        self.mtuProbes += 1;
        ref self.seal(mem.addr(pl), now, ref out);
        self.bytesSentTotal += out.len();
    }
}
