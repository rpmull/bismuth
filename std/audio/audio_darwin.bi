// audio on macOS: no device backend yet (CoreAudio's AudioQueue is the
// plan). The mixer, the decoders and the Offline backend work as
// everywhere else.

fn sysBackends(BackendKind k) : List<Shared<Backend>> ! AudioError {
    AudioError.Unsupported("audio output is not supported on macOS yet; the offline backend works")
}
