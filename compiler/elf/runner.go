package elf

import (
	"os"
	"os/exec"
	"runtime"
)

// ARM64Command returns a command that runs the AArch64 Linux executable
// exe: directly on an arm64 Linux host, else under qemu-aarch64 with the
// cross libc of /usr/aarch64-linux-gnu (Debian's libc6-arm64-cross). ok is
// false when neither works here. Tests use it to run what the backend
// writes.
func ARM64Command(exe string, args ...string) (cmd *exec.Cmd, ok bool) {
	if runtime.GOOS == "linux" && runtime.GOARCH == "arm64" {
		return exec.Command(exe, args...), true
	}
	q, err := exec.LookPath("qemu-aarch64")
	if err != nil {
		return nil, false
	}
	sysroot := "/usr/aarch64-linux-gnu"
	if _, err := os.Stat(sysroot + arm64Interp); err != nil {
		return nil, false
	}
	return exec.Command(q, append([]string{"-L", sysroot, exe}, args...)...), true
}
