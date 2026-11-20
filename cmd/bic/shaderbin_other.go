//go:build !windows && !darwin

package main

func shaderCompilerID(kind string) string { return kind }

func compileDXBC(hlsl, name, entry, profile string) ([]byte, error) { return nil, errNoCompiler }

func compileMetalLib(msl, name string) ([]byte, error) { return nil, errNoCompiler }
