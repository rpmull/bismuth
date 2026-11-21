// sys on Linux and macOS (a port of install/sys_other.go): no registry,
// nothing to broadcast. The registry calls are never reached here, since
// systemRegistry fails first.

import minstall.osys;

// systemRegistry is Go's systemRegistry: "" when the real registry can be
// used, or why not.
fn systemRegistry(bool system) : str { "the Windows registry is only on Windows" }

fn regGetString(bool system, view str key, view str name, ref str val, ref bool expand) : str { systemRegistry(system) }

fn regSetString(bool system, view str key, view str name, view str val, bool expand) : str { systemRegistry(system) }

fn regDeleteValue(bool system, view str key, view str name) : str { systemRegistry(system) }

fn regKeyInfo(bool system, view str key, ref bool exists, ref bool empty) : str { systemRegistry(system) }

fn regDeleteKey(bool system, view str key) : str { systemRegistry(system) }

fn regDeleteTree(bool system, view str key) : str { systemRegistry(system) }

fn broadcastEnvironment() {}

fn notifyAssociations() {}

fn removeRunning(view str p) : str { osys.remove(p) }
