package main

import (
	"fmt"
	"syscall"
	"unsafe"
)

var (
	d3dcompiler = syscall.NewLazyDLL("d3dcompiler_47.dll")
	d3dCompile  = d3dcompiler.NewProc("D3DCompile")
)

// D3DCOMPILE_OPTIMIZATION_LEVEL3 | D3DCOMPILE_ENABLE_STRICTNESS, as the
// D3D backends use when they compile at load
const d3dFlags = 1<<15 | 1<<11

func shaderCompilerID(kind string) string {
	if kind == "dxbc" {
		return fmt.Sprintf("d3dcompiler_47 flags %d", d3dFlags)
	}
	return kind
}

var moveMemory = syscall.NewLazyDLL("kernel32.dll").NewProc("RtlMoveMemory")

// blobBytes copies an ID3DBlob's contents and releases it.
func blobBytes(blob unsafe.Pointer) []byte {
	if blob == nil {
		return nil
	}
	vtbl := (*[5]uintptr)(*(*unsafe.Pointer)(blob))
	p, _, _ := syscall.SyscallN(vtbl[3], uintptr(blob)) // GetBufferPointer
	n, _, _ := syscall.SyscallN(vtbl[4], uintptr(blob)) // GetBufferSize
	out := make([]byte, n)
	if n > 0 {
		moveMemory.Call(uintptr(unsafe.Pointer(&out[0])), p, n)
	}
	syscall.SyscallN(vtbl[2], uintptr(blob)) // Release
	return out
}

func compileDXBC(hlsl, name, entry, profile string) ([]byte, error) {
	if err := d3dcompiler.Load(); err != nil {
		return nil, errNoCompiler
	}
	src := []byte(hlsl)
	if len(src) == 0 {
		return nil, fmt.Errorf("no HLSL")
	}
	cname := append([]byte(name), 0)
	centry := append([]byte(entry), 0)
	cprof := append([]byte(profile), 0)
	var code, errs unsafe.Pointer
	hr, _, _ := d3dCompile.Call(uintptr(unsafe.Pointer(&src[0])), uintptr(len(src)), uintptr(unsafe.Pointer(&cname[0])), 0, 0,
		uintptr(unsafe.Pointer(&centry[0])), uintptr(unsafe.Pointer(&cprof[0])), d3dFlags, 0,
		uintptr(unsafe.Pointer(&code)), uintptr(unsafe.Pointer(&errs)))
	msg := blobBytes(errs)
	if int32(hr) < 0 {
		blobBytes(code)
		return nil, fmt.Errorf("D3DCompile %s (%s) failed (HRESULT 0x%08x): %s", name, profile, uint32(hr), msg)
	}
	return blobBytes(code), nil
}

func compileMetalLib(msl, name string) ([]byte, error) { return nil, errNoCompiler }
