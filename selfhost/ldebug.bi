// ldebug: positions and debug information (a port of lower_debug.go). Stubs.
import lower;
fn cNameOf(ref lower.Lower L, int fd) : str { "" }
fn libOf(ref lower.Lower L, int fd) : str { "" }
fn irPos(ref lower.Lower L, int node) : int { 0 }
fn setPos(ref lower.Lower L, int node) : int { 0 }
fn addVar(ref lower.Lower L, int s, int t, int storage, bool isRef, int param) {}
