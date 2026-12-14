// Audio backend selection on OSMX: offline rendering works everywhere;
// no real-time audio hardware driver yet.

fn sysBackends(BackendKind k) : List<Shared<Backend>> ! AudioError {
    AudioError.NoDevice("no realtime audio device on OSMX (use audio.offline())")
}
