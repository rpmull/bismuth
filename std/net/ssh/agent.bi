// ssh-agent's protocol (draft-miller-ssh-agent): listing the keys an agent
// holds and having it sign with one. The agent is reached through
// $SSH_AUTH_SOCK (a Unix socket) on Linux and macOS and OpenSSH's named
// pipe on Windows (agent_unix.bi, agent_windows.bi).
//
//   var agent = ssh.connectAgent()?;
//   let r = await client.authAgent("ryan", ref agent)?;
//   agent.close();

const AGENT_FAILURE = 5;
const AGENTC_REQUEST_IDENTITIES = 11;
const AGENT_IDENTITIES_ANSWER = 12;
const AGENTC_SIGN_REQUEST = 13;
const AGENT_SIGN_RESPONSE = 14;
const AGENT_MAX_MESSAGE = 262144;

// AgentIdentity is a key the agent holds.
struct AgentIdentity {
    PublicKey key;
    List<u8> blob;
    str comment;
}

// Agent is a connection to an ssh-agent.
struct Agent {
    priv int h;          // a socket descriptor, or a pipe HANDLE on Windows
    priv bool open;

    // identities lists the agent's keys (kinds this package cannot use
    // included, as PublicKey.Other).
    fn identities(ref self) : List<AgentIdentity> ! SshError unsafe {
        var w = Writer.new();
        ref w.byte(AGENTC_REQUEST_IDENTITIES);
        let m = ref self.roundTrip(w)?;
        var r = Reader.over(m);
        if ref r.byte()? != AGENT_IDENTITIES_ANSWER { return SshError.Protocol("ssh-agent refused to list its keys"); }
        let n = ref r.uint32()?;
        var out = List<AgentIdentity>();
        for i in 0..n {
            let blob = ref r.string()?;
            let comment = ref r.text()?;
            match PublicKey.decode(blob) {
                Ok(k) => ref out.push(AgentIdentity { key: k, blob: blob, comment: comment }),
                Err(e) => {},
            }
        }
        out
    }

    // sign has the agent sign data with the key whose blob is given;
    // flags are SSH_AGENT_RSA_SHA2_256 (2) or _512 (4) for RSA keys. It
    // returns the signature blob.
    fn sign(ref self, view List<u8> blob, view List<u8> data, int flags) : List<u8> ! SshError unsafe {
        var w = Writer.new();
        ref w.byte(AGENTC_SIGN_REQUEST);
        ref w.string(blob);
        ref w.string(data);
        ref w.uint32(flags);
        let m = ref self.roundTrip(w)?;
        var r = Reader.over(m);
        if ref r.byte()? != AGENT_SIGN_RESPONSE { return SshError.Key("ssh-agent refused to sign"); }
        ref r.string()
    }

    fn close(ref self) unsafe {
        if self.open {
            agentClose(self.h);
            self.open = false;
        }
    }

    fn drop(ref self) { ref self.close(); }

    // roundTrip sends one message and reads the answer.
    priv fn roundTrip(ref self, view Writer w) : List<u8> ! SshError unsafe {
        if !self.open { return SshError.Closed; }
        var [4]u8 len;
        let lp = mem.cast<u8>(mem.addr(len));
        putBe32(lp, w.len());
        if !agentWrite(self.h, lp, 4) || !agentWrite(self.h, w.rawData(), w.len()) { return SshError.Closed; }
        if !agentRead(self.h, lp, 4) { return SshError.Closed; }
        let n = be32At(lp);
        if n < 1 || n > AGENT_MAX_MESSAGE { return SshError.Protocol("ssh-agent message of {n} bytes"); }
        let buf = mem.alloc<u8>(n);
        if !agentRead(self.h, buf, n) {
            mem.free(buf);
            return SshError.Closed;
        }
        List<u8>.fromRaw(buf, n, n)
    }
}

// connectAgent connects to an ssh-agent: path, or $SSH_AUTH_SOCK (on
// Windows OpenSSH's pipe, \\.\pipe\openssh-ssh-agent).
fn connectAgent(str path = "") : Agent ! SshError {
    let p = path.isEmpty() ? defaultAgentPath() : path;
    if p.isEmpty() { return SshError.Closed; }
    let h = agentOpen(p);
    if h < 0 { return SshError.NetError(net.NetError.Refused(p)); }
    Agent { h: h, open: true }
}
