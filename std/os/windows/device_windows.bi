// Devices through SetupAPI (setupapi): the interfaces a device class
// exposes, by path, to open with CreateFileW (a virtual display driver's
// control interface, a HID device, a disk).

import std.interop.com;

@link("setupapi") extern c fn SetupDiGetClassDevsW(*com.Guid cls, *u16 enumerator, int hwnd, u32 flags) : int;
@link("setupapi") extern c fn SetupDiEnumDeviceInterfaces(int set, *u8 devInfo, *com.Guid cls, u32 index, *DeviceInterfaceData data) : i32;
@link("setupapi") extern c fn SetupDiGetDeviceInterfaceDetailW(int set, *DeviceInterfaceData data, *u8 detail, u32 size, *u32 need, *u8 devInfo) : i32;
@link("setupapi") extern c fn SetupDiDestroyDeviceInfoList(int set) : i32;

// SetupDiGetClassDevsW flags
const DIGCF_DEFAULT = 1;
const DIGCF_PRESENT = 2;
const DIGCF_ALLCLASSES = 4;
const DIGCF_PROFILE = 8;
const DIGCF_DEVICEINTERFACE = 16;

// SP_DEVICE_INTERFACE_DATA (setupapi.h)
struct DeviceInterfaceData {
    u32 size = 32;
    com.Guid cls = com.GUID_NULL;
    u32 flags = 0;
    u64 reserved = 0;
}

comptime assert sizeof(DeviceInterfaceData) == 32;

// DeviceInterface is one interface of a device: the path to open it by,
// and SPINT_* flags (1 active, 2 default, 4 removed).
struct DeviceInterface {
    str path;
    int flags;
}

// deviceInterfaces lists the interfaces of a device interface class
// (GUID_DEVINTERFACE_*), of devices present now unless presentOnly is
// false.
fn deviceInterfaces(com.Guid cls, bool presentOnly = true) : List<DeviceInterface> ! WinError unsafe {
    var c = cls;
    let flags = DIGCF_DEVICEINTERFACE | (presentOnly ? DIGCF_PRESENT : 0);
    let set = SetupDiGetClassDevsW(mem.addr(c), mem.null<u16>(), 0, u32.wrap(flags));
    if set == -1 { return lastError("SetupDiGetClassDevsW {cls}"); }
    defer SetupDiDestroyDeviceInfoList(set);
    var List<DeviceInterface> out = [];
    var u32 i = 0;
    loop {
        var data = DeviceInterfaceData {};
        if SetupDiEnumDeviceInterfaces(set, mem.null<u8>(), mem.addr(c), i, mem.addr(data)) == 0 {
            let e = lastError("SetupDiEnumDeviceInterfaces");
            if e.code == ERROR_NO_MORE_ITEMS { break; }
            return e;
        }
        i += 1;
        var u32 need = 0;
        SetupDiGetDeviceInterfaceDetailW(set, mem.addr(data), mem.null<u8>(), 0, mem.addr(need), mem.null<u8>());
        if need == 0 { return lastError("SetupDiGetDeviceInterfaceDetailW"); }
        // SP_DEVICE_INTERFACE_DETAIL_DATA_W: cbSize (8 on x64, the struct's
        // padded size), then DevicePath from offset 4
        let detail = mem.allocZeroed<u8>(int(need) + 2);
        mem.cast<u32>(detail)[0] = 8;
        if SetupDiGetDeviceInterfaceDetailW(set, mem.addr(data), detail, need, mem.null<u32>(), mem.null<u8>()) == 0 {
            let e = lastError("SetupDiGetDeviceInterfaceDetailW");
            mem.free(detail);
            return e;
        }
        ref out.push(DeviceInterface { path: fromWideZ(mem.cast<u16>(mem.offset(detail, 4))), flags: int(data.flags) });
        mem.free(detail);
    }
    out
}
