// COM outside Windows: C++ objects of COM's shape work as on Windows, but
// there is no COM runtime and no system text for HRESULTs.

fn sysMessage(i32 hr) : str { "" }
