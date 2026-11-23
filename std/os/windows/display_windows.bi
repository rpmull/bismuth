// Display configuration through CCD, the Connecting and Configuring
// Displays API (user32): the paths from sources (what the desktop draws)
// to targets (monitors), their modes, the names of both, and applying a
// changed configuration, as Windows' display settings do.
//
//   var cfg = windows.queryDisplayConfig()?;
//   for p in cfg.paths { print("{windows.sourceName(p.sourceAdapter, p.sourceId)?}"); }
//   let i = cfg.paths[0].sourceModeIdx;
//   ref cfg.modes[i].setSourcePosition(1920, 0);
//   windows.setDisplayConfig(cfg, windows.SDC_APPLY | windows.SDC_USE_SUPPLIED_DISPLAY_CONFIG | windows.SDC_SAVE_TO_DATABASE)?;

@link("user32") extern c fn GetDisplayConfigBufferSizes(u32 flags, *u32 paths, *u32 modes) : i32;
@link("user32") extern c fn QueryDisplayConfig(u32 flags, *u32 np, *PathInfo paths, *u32 nm, *ModeInfo modes, *u32 topology) : i32;
@link("user32") extern c fn DisplayConfigGetDeviceInfo(*u8 req) : i32;
@link("user32") extern c fn SetDisplayConfig(u32 np, *PathInfo paths, u32 nm, *ModeInfo modes, u32 flags) : i32;

// QueryDisplayConfig flags
const QDC_ALL_PATHS = 1;
const QDC_ONLY_ACTIVE_PATHS = 2;
const QDC_DATABASE_CURRENT = 4;
// SetDisplayConfig flags
const SDC_TOPOLOGY_INTERNAL = 1;
const SDC_TOPOLOGY_CLONE = 2;
const SDC_TOPOLOGY_EXTEND = 4;
const SDC_TOPOLOGY_EXTERNAL = 8;
const SDC_TOPOLOGY_SUPPLIED = 16;
const SDC_USE_SUPPLIED_DISPLAY_CONFIG = 32;
const SDC_VALIDATE = 64;
const SDC_APPLY = 128;
const SDC_NO_OPTIMIZATION = 256;
const SDC_SAVE_TO_DATABASE = 512;
const SDC_ALLOW_CHANGES = 1024;
const SDC_PATH_PERSIST_IF_REQUIRED = 2048;
const SDC_FORCE_MODE_ENUMERATION = 4096;
const SDC_ALLOW_PATH_ORDER_CHANGES = 8192;
const SDC_VIRTUAL_MODE_AWARE = 32768;
// DISPLAYCONFIG_PATH_INFO.flags and the source's and target's mode index
const DISPLAYCONFIG_PATH_ACTIVE = 1;
const DISPLAYCONFIG_PATH_MODE_IDX_INVALID = 4294967295;
// DISPLAYCONFIG_MODE_INFO_TYPE
const DISPLAYCONFIG_MODE_INFO_TYPE_SOURCE = 1;
const DISPLAYCONFIG_MODE_INFO_TYPE_TARGET = 2;
const DISPLAYCONFIG_MODE_INFO_TYPE_DESKTOP_IMAGE = 3;

// Luid is a LUID: an adapter's id, unique until the machine restarts.
struct Luid {
    u32 low = 0;
    i32 high = 0;

    // value is the LUID as one number (high << 32 | low).
    fn value(view self) : int { (int(self.high) << 32) | int(self.low) }
}

comptime assert sizeof(Luid) == 8;

// PathInfo is a DISPLAYCONFIG_PATH_INFO: a source on an adapter shown on
// a target, with the indexes of their modes in DisplayConfig.modes.
struct PathInfo {
    Luid sourceAdapter = Luid {};
    u32 sourceId = 0;
    u32 sourceModeIdx = 0;          // DISPLAYCONFIG_PATH_MODE_IDX_INVALID: none
    u32 sourceStatus = 0;
    Luid targetAdapter = Luid {};
    u32 targetId = 0;
    u32 targetModeIdx = 0;
    u32 outputTechnology = 0;       // DISPLAYCONFIG_VIDEO_OUTPUT_TECHNOLOGY: HDMI 5, DisplayPort 10, internal 0x80000000, ...
    u32 rotation = 0;               // 1 none, 2 90°, 3 180°, 4 270°
    u32 scaling = 0;
    u32 refreshNumerator = 0;
    u32 refreshDenominator = 0;
    u32 scanLineOrdering = 0;
    i32 targetAvailable = 0;
    u32 targetStatus = 0;
    u32 flags = 0;                  // DISPLAYCONFIG_PATH_ACTIVE

    fn isActive(view self) : bool { (int(self.flags) & DISPLAYCONFIG_PATH_ACTIVE) != 0 }
}

comptime assert sizeof(PathInfo) == 72;
comptime assert offsetof(PathInfo, targetAdapter) == 20;
comptime assert offsetof(PathInfo, refreshNumerator) == 48;
comptime assert offsetof(PathInfo, flags) == 68;

// ModeInfo is a DISPLAYCONFIG_MODE_INFO: a source mode (size, pixel
// format, position on the desktop), a target mode (the video signal) or a
// desktop image, by infoType, in the union read by the methods.
struct ModeInfo {
    u32 infoType = 0;
    u32 id = 0;
    Luid adapter = Luid {};
    [6]u64 data = [0, 0, 0, 0, 0, 0];

    fn isSource(view self) : bool { int(self.infoType) == DISPLAYCONFIG_MODE_INFO_TYPE_SOURCE }

    fn isTarget(view self) : bool { int(self.infoType) == DISPLAYCONFIG_MODE_INFO_TYPE_TARGET }

    // source is a source mode's DISPLAYCONFIG_SOURCE_MODE.
    fn source(view self) : SourceMode unsafe {
        var d = self.data;
        let p = mem.cast<u8>(mem.addr(d));
        SourceMode {
            width: int(mem.cast<u32>(p)[0]),
            height: int(mem.cast<u32>(mem.offset(p, 4))[0]),
            pixelFormat: int(mem.cast<u32>(mem.offset(p, 8))[0]),
            x: int(mem.cast<i32>(mem.offset(p, 12))[0]),
            y: int(mem.cast<i32>(mem.offset(p, 16))[0]),
        }
    }

    // setSourcePosition moves a source mode on the desktop (the primary
    // display is the one at 0, 0).
    fn setSourcePosition(ref self, int x, int y) unsafe {
        let p = mem.cast<u8>(mem.addr(self.data));
        mem.cast<i32>(mem.offset(p, 12))[0] = i32.wrap(x);
        mem.cast<i32>(mem.offset(p, 16))[0] = i32.wrap(y);
    }

    // setSourceSize sets a source mode's resolution.
    fn setSourceSize(ref self, int width, int height) unsafe {
        let p = mem.cast<u8>(mem.addr(self.data));
        mem.cast<u32>(p)[0] = u32.wrap(width);
        mem.cast<u32>(mem.offset(p, 4))[0] = u32.wrap(height);
    }

    // target is a target mode's DISPLAYCONFIG_VIDEO_SIGNAL_INFO.
    fn target(view self) : TargetMode unsafe {
        var d = self.data;
        let p = mem.cast<u8>(mem.addr(d));
        let u = mem.cast<u32>(p);
        TargetMode {
            pixelRate: mem.cast<int>(p)[0],
            hSyncNumerator: int(u[2]),
            hSyncDenominator: int(u[3]),
            vSyncNumerator: int(u[4]),
            vSyncDenominator: int(u[5]),
            activeWidth: int(u[6]),
            activeHeight: int(u[7]),
            totalWidth: int(u[8]),
            totalHeight: int(u[9]),
            videoStandard: int(u[10]),
            scanLineOrdering: int(u[11]),
        }
    }
}

comptime assert sizeof(ModeInfo) == 64;
comptime assert offsetof(ModeInfo, data) == 16;

// SourceMode is what the desktop draws for one source.
struct SourceMode {
    int width;
    int height;
    int pixelFormat;    // DISPLAYCONFIG_PIXELFORMAT: 4 is 32 bpp
    int x;
    int y;
}

// TargetMode is the signal a target is driven with; the refresh rate is
// vSyncNumerator / vSyncDenominator.
struct TargetMode {
    int pixelRate;
    int hSyncNumerator;
    int hSyncDenominator;
    int vSyncNumerator;
    int vSyncDenominator;
    int activeWidth;
    int activeHeight;
    int totalWidth;
    int totalHeight;
    int videoStandard;
    int scanLineOrdering;
}

// DisplayConfig is the paths and modes QueryDisplayConfig gives, and
// SetDisplayConfig takes back.
struct DisplayConfig {
    List<PathInfo> paths;
    List<ModeInfo> modes;
}

// queryDisplayConfig reads the display configuration: the active paths
// (QDC_ONLY_ACTIVE_PATHS, the default) or every possible one
// (QDC_ALL_PATHS).
fn queryDisplayConfig(int flags = QDC_ONLY_ACTIVE_PATHS) : DisplayConfig ! WinError unsafe {
    loop {
        var u32 np = 0;
        var u32 nm = 0;
        let r = int(GetDisplayConfigBufferSizes(u32.wrap(flags), mem.addr(np), mem.addr(nm)));
        if r != 0 { return winErr("GetDisplayConfigBufferSizes", r); }
        var List<PathInfo> paths = [];
        for i in 0..int(np) { ref paths.push(PathInfo {}); }
        var List<ModeInfo> modes = [];
        for i in 0..int(nm) { ref modes.push(ModeInfo {}); }
        let q = int(QueryDisplayConfig(u32.wrap(flags), mem.addr(np), paths.asMutSlice().data(), mem.addr(nm), modes.asMutSlice().data(), mem.null<u32>()));
        // the configuration changed between the calls: size it again
        if q == ERROR_INSUFFICIENT_BUFFER { continue; }
        if q != 0 { return winErr("QueryDisplayConfig", q); }
        ref paths.truncate(int(np));
        ref modes.truncate(int(nm));
        return DisplayConfig { paths: paths, modes: modes };
    }
}

// setDisplayConfig applies (SDC_APPLY), checks (SDC_VALIDATE) or saves a
// configuration; with SDC_USE_SUPPLIED_DISPLAY_CONFIG it is cfg's, with
// SDC_TOPOLOGY_* (and an empty cfg) one of the standard topologies.
fn setDisplayConfig(view DisplayConfig cfg, int flags) : void ! WinError unsafe {
    var paths = cfg.paths.clone();
    var modes = cfg.modes.clone();
    let pp = paths.isEmpty() ? mem.null<PathInfo>() : paths.asMutSlice().data();
    let mp = modes.isEmpty() ? mem.null<ModeInfo>() : modes.asMutSlice().data();
    let r = int(SetDisplayConfig(u32.wrap(paths.len()), pp, u32.wrap(modes.len()), mp, u32.wrap(flags)));
    if r != 0 { return winErr("SetDisplayConfig", r); }
}

// sourceName is a source's GDI device name, \\.\DISPLAY1
// (DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME).
fn sourceName(Luid adapter, u32 id) : str ! WinError unsafe {
    // DISPLAYCONFIG_DEVICE_INFO_HEADER (type, size, adapterId, id: 20
    // bytes), then viewGdiDeviceName[32]: 84 bytes
    let p = deviceInfo(1, 84, adapter, id)?;
    let s = fromWideZ(mem.cast<u16>(mem.offset(p, 20)));
    mem.free(p);
    s
}

// TargetName is a monitor's names (DISPLAYCONFIG_TARGET_DEVICE_NAME).
struct TargetName {
    str friendlyName;       // from its EDID: "DELL U2720Q"; "" for some internal panels
    str devicePath;         // its device interface path
    int outputTechnology;
    int edidManufacturer;
    int edidProduct;
    int connectorInstance;
}

// targetName names a target (DISPLAYCONFIG_DEVICE_INFO_GET_TARGET_NAME).
fn targetName(Luid adapter, u32 id) : TargetName ! WinError unsafe {
    // the header, flags (20), outputTechnology (24), edidManufactureId
    // (28), edidProductCodeId (30), connectorInstance (32),
    // monitorFriendlyDeviceName[64] (36), monitorDevicePath[128] (164): 420
    let p = deviceInfo(2, 420, adapter, id)?;
    let t = TargetName {
        friendlyName: fromWideZ(mem.cast<u16>(mem.offset(p, 36))),
        devicePath: fromWideZ(mem.cast<u16>(mem.offset(p, 164))),
        outputTechnology: int(mem.cast<u32>(mem.offset(p, 24))[0]),
        edidManufacturer: int(mem.cast<u16>(mem.offset(p, 28))[0]),
        edidProduct: int(mem.cast<u16>(mem.offset(p, 30))[0]),
        connectorInstance: int(mem.cast<u32>(mem.offset(p, 32))[0]),
    };
    mem.free(p);
    t
}

// deviceInfo makes a DisplayConfigGetDeviceInfo request of a type and
// size and returns the answer (free it).
unsafe fn deviceInfo(int kind, int size, Luid adapter, u32 id) : *u8 ! WinError {
    let p = mem.allocZeroed<u8>(size);
    let h = mem.cast<u32>(p);
    h[0] = u32.wrap(kind);
    h[1] = u32.wrap(size);
    h[2] = adapter.low;
    mem.cast<i32>(mem.offset(p, 12))[0] = adapter.high;
    h[4] = id;
    let r = int(DisplayConfigGetDeviceInfo(p));
    if r != 0 {
        mem.free(p);
        return winErr("DisplayConfigGetDeviceInfo {kind}", r);
    }
    p
}
