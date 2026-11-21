// The transport on Windows: not written yet (D-Bus is a Linux desktop
// service), so connecting returns DbusError.Unsupported. Messages, values
// and the wire format work on every OS.

fn sysUid() : int { 0 }

fn sysCloseFd(i32 fd) {}

fn sysConnectUnix(view str path, bool abstract) : i32 ! DbusError { DbusError.Unsupported("D-Bus connections on Windows") }

fn sysSend(i32 fd, *u8 p, int n, *i32 fds, int nfds) : int { -3 }

fn sysRecv(i32 fd, *u8 p, int n, ref List<i32> fds) : int { -2 }

fn sysCanPassFds() : bool { false }

fn errno() : int { 0 }

fn errText(int e) : str { "not supported" }
