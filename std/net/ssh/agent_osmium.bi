// ssh-agent on Osmium OS: no local Unix-domain ssh-agent socket.

fn defaultAgentPath() : str { "" }
fn agentOpen(view str path) : int { -1 }
fn agentWrite(int h, *u8 p, int n) : bool { false }
fn agentRead(int h, *u8 p, int n) : bool { false }
fn agentClose(int h) {}
