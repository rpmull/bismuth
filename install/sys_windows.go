//go:build windows

package install

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"syscall"
	"unsafe"
)

var (
	advapi32                = syscall.NewLazyDLL("advapi32.dll")
	procRegCreateKeyExW     = advapi32.NewProc("RegCreateKeyExW")
	procRegSetValueExW      = advapi32.NewProc("RegSetValueExW")
	procRegDeleteValueW     = advapi32.NewProc("RegDeleteValueW")
	procRegDeleteKeyW       = advapi32.NewProc("RegDeleteKeyW")
	procRegDeleteTreeW      = advapi32.NewProc("RegDeleteTreeW")
	user32                  = syscall.NewLazyDLL("user32.dll")
	procSendMessageTimeoutW = user32.NewProc("SendMessageTimeoutW")
	shell32                 = syscall.NewLazyDLL("shell32.dll")
	procSHChangeNotify      = shell32.NewProc("SHChangeNotify")
)

const (
	keyQueryValue       = 0x0001
	keySetValue         = 0x0002
	keyEnumerateSubKeys = 0x0008
	regSZ               = 1
	regExpandSZ         = 2
)

// winRegistry is the real registry, one hive of it.
type winRegistry struct{ hive syscall.Handle }

func systemRegistry(system bool) (Registry, error) {
	if system {
		return &winRegistry{syscall.HKEY_LOCAL_MACHINE}, nil
	}
	return &winRegistry{syscall.HKEY_CURRENT_USER}, nil
}

func utf16(s string) *uint16 {
	p, _ := syscall.UTF16PtrFromString(s)
	return p
}

func notFound(err error) bool { return err == syscall.ERROR_FILE_NOT_FOUND }

func (r *winRegistry) open(key string, access uint32) (syscall.Handle, error) {
	var h syscall.Handle
	err := syscall.RegOpenKeyEx(r.hive, utf16(key), 0, access, &h)
	if notFound(err) {
		return 0, ErrNotFound
	}
	if err != nil {
		return 0, fmt.Errorf("opening %s: %w", key, err)
	}
	return h, nil
}

func (r *winRegistry) GetString(key, name string) (string, bool, error) {
	h, err := r.open(key, keyQueryValue)
	if err != nil {
		return "", false, err
	}
	defer syscall.RegCloseKey(h)
	n := uint32(256)
	for {
		buf := make([]uint16, n/2+1)
		var typ uint32
		size := uint32(len(buf) * 2)
		err := syscall.RegQueryValueEx(h, utf16(name), nil, &typ, (*byte)(unsafe.Pointer(&buf[0])), &size)
		if err == syscall.ERROR_MORE_DATA {
			n = size
			continue
		}
		if notFound(err) {
			return "", false, ErrNotFound
		}
		if err != nil {
			return "", false, fmt.Errorf("reading %s\\%s: %w", key, name, err)
		}
		if typ != regSZ && typ != regExpandSZ {
			return "", false, fmt.Errorf("%s\\%s is not a string value", key, name)
		}
		return syscall.UTF16ToString(buf[:size/2]), typ == regExpandSZ, nil
	}
}

func (r *winRegistry) SetString(key, name, val string, expand bool) error {
	var h syscall.Handle
	var disp uint32
	rc, _, _ := procRegCreateKeyExW.Call(uintptr(r.hive), uintptr(unsafe.Pointer(utf16(key))), 0, 0, 0,
		keySetValue|keyQueryValue, 0, uintptr(unsafe.Pointer(&h)), uintptr(unsafe.Pointer(&disp)))
	if rc != 0 {
		return fmt.Errorf("creating %s: %w", key, syscall.Errno(rc))
	}
	defer syscall.RegCloseKey(h)
	data, _ := syscall.UTF16FromString(val)
	typ := uint32(regSZ)
	if expand {
		typ = regExpandSZ
	}
	rc, _, _ = procRegSetValueExW.Call(uintptr(h), uintptr(unsafe.Pointer(utf16(name))), 0, uintptr(typ),
		uintptr(unsafe.Pointer(&data[0])), uintptr(len(data)*2))
	if rc != 0 {
		return fmt.Errorf("writing %s\\%s: %w", key, name, syscall.Errno(rc))
	}
	return nil
}

func (r *winRegistry) DeleteValue(key, name string) error {
	h, err := r.open(key, keySetValue)
	if err == ErrNotFound {
		return nil
	}
	if err != nil {
		return err
	}
	defer syscall.RegCloseKey(h)
	rc, _, _ := procRegDeleteValueW.Call(uintptr(h), uintptr(unsafe.Pointer(utf16(name))))
	if rc != 0 && !notFound(syscall.Errno(rc)) {
		return fmt.Errorf("deleting %s\\%s: %w", key, name, syscall.Errno(rc))
	}
	return nil
}

func (r *winRegistry) KeyInfo(key string) (bool, bool, error) {
	h, err := r.open(key, keyQueryValue|keyEnumerateSubKeys)
	if err == ErrNotFound {
		return false, false, nil
	}
	if err != nil {
		return false, false, err
	}
	defer syscall.RegCloseKey(h)
	var subkeys, values uint32
	if err := syscall.RegQueryInfoKey(h, nil, nil, nil, &subkeys, nil, nil, &values, nil, nil, nil, nil); err != nil {
		return true, false, err
	}
	return true, subkeys == 0 && values == 0, nil
}

func (r *winRegistry) DeleteKey(key string) error {
	rc, _, _ := procRegDeleteKeyW.Call(uintptr(r.hive), uintptr(unsafe.Pointer(utf16(key))))
	if rc != 0 && !notFound(syscall.Errno(rc)) {
		return fmt.Errorf("deleting %s: %w", key, syscall.Errno(rc))
	}
	return nil
}

func (r *winRegistry) DeleteTree(key string) error {
	rc, _, _ := procRegDeleteTreeW.Call(uintptr(r.hive), uintptr(unsafe.Pointer(utf16(key))))
	if rc != 0 && !notFound(syscall.Errno(rc)) {
		return fmt.Errorf("deleting %s: %w", key, syscall.Errno(rc))
	}
	return nil
}

// broadcastEnvironment tells Explorer and other top-level windows that the
// environment changed, so terminals started from them get the new Path.
func broadcastEnvironment() {
	const hwndBroadcast, wmSettingChange, smtoAbortIfHung = 0xffff, 0x001a, 0x0002
	var res uintptr
	procSendMessageTimeoutW.Call(hwndBroadcast, wmSettingChange, 0, uintptr(unsafe.Pointer(utf16("Environment"))),
		smtoAbortIfHung, 5000, uintptr(unsafe.Pointer(&res)))
}

// notifyAssociations makes Explorer reread file associations (icons, verbs).
func notifyAssociations() {
	const shcneAssocChanged, shcnfIDList = 0x08000000, 0
	procSHChangeNotify.Call(shcneAssocChanged, shcnfIDList, 0, 0)
}

// removeRunning takes the running bic.exe away: Windows refuses to delete
// it, but it can be renamed, so it moves to the temporary directory (or
// aside in place) and a detached cmd deletes it once this process exits.
func removeRunning(p string) error {
	dst := filepath.Join(os.TempDir(), fmt.Sprintf("bic-uninstalled-%d-%s", os.Getpid(), filepath.Base(p)))
	if err := os.Rename(p, dst); err != nil {
		if dst, err = moveAside(p); err != nil {
			return err
		}
	}
	c := exec.Command(os.Getenv("ComSpec"))
	if c.Path == "" {
		c = exec.Command("cmd.exe")
	}
	c.SysProcAttr = &syscall.SysProcAttr{
		HideWindow:    true,
		CreationFlags: 0x08000000 | 0x00000200, // CREATE_NO_WINDOW | CREATE_NEW_PROCESS_GROUP
		// cmd strips the outer quotes of /c's argument
		CmdLine: `cmd.exe /d /c "ping -n 3 127.0.0.1 >nul & del /f /q "` + dst + `""`,
	}
	if err := c.Start(); err == nil {
		c.Process.Release()
	}
	return nil
}
