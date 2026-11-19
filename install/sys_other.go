//go:build !windows

package install

import (
	"errors"
	"os"
)

func systemRegistry(bool) (Registry, error) {
	return nil, errors.New("the Windows registry is only on Windows")
}

func broadcastEnvironment() {}
func notifyAssociations()   {}

func removeRunning(p string) error { return os.Remove(p) }
