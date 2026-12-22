// An ESP32 has no ssh-agent.

fn defaultAgentPath() : str { "" }
fn agentOpen(view str path) : int { -1 }
fn agentWrite(int h, *u8 p, int n) : bool { false }
fn agentRead(int h, *u8 p, int n) : bool { false }
fn agentClose(int h) {}
