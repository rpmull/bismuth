// opener on macOS: open(1), which LaunchServices answers.

import std.io.fs;
import std.os;

fn sysOpen(str target, bool isPath) : void ! OpenError { launch(["/usr/bin/open", target]) }

fn sysReveal(str path) : void ! OpenError { launch(["/usr/bin/open", "-R", path]) }
