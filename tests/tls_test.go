package tests

// TLS over loopback. The certificates are made here, at test time, with
// Go's crypto (no openssl command needed): a CA and a server certificate
// for localhost and 127.0.0.1 signed by it. tls/loopback.bi then runs a
// TLS echo server, https and wss with them; it prints "skip: no OpenSSL"
// on a machine without libssl, and the test skips. tls/nolib.bi runs with
// BISMUTH_LIBSSL naming a missing library, so TLS must fail cleanly.

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"math/big"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
	"time"
)

func writePEM(t *testing.T, path, kind string, der []byte) {
	t.Helper()
	if err := os.WriteFile(path, pem.EncodeToMemory(&pem.Block{Type: kind, Bytes: der}), 0o600); err != nil {
		t.Fatal(err)
	}
}

// makeCerts writes ca.pem, cert.pem and key.pem into dir.
func makeCerts(t *testing.T, dir string) {
	t.Helper()
	caKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	ca := &x509.Certificate{
		SerialNumber:          big.NewInt(1),
		Subject:               pkix.Name{CommonName: "bismuth test CA"},
		NotBefore:             now.Add(-time.Hour),
		NotAfter:              now.Add(24 * time.Hour),
		IsCA:                  true,
		BasicConstraintsValid: true,
		KeyUsage:              x509.KeyUsageCertSign | x509.KeyUsageDigitalSignature,
	}
	caDER, err := x509.CreateCertificate(rand.Reader, ca, ca, &caKey.PublicKey, caKey)
	if err != nil {
		t.Fatal(err)
	}
	caCert, _ := x509.ParseCertificate(caDER)
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	leaf := &x509.Certificate{
		SerialNumber: big.NewInt(2),
		Subject:      pkix.Name{CommonName: "localhost"},
		NotBefore:    now.Add(-time.Hour),
		NotAfter:     now.Add(24 * time.Hour),
		DNSNames:     []string{"localhost"},
		IPAddresses:  []net.IP{net.ParseIP("127.0.0.1")},
		KeyUsage:     x509.KeyUsageDigitalSignature,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}
	leafDER, err := x509.CreateCertificate(rand.Reader, leaf, caCert, &key.PublicKey, caKey)
	if err != nil {
		t.Fatal(err)
	}
	keyDER, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		t.Fatal(err)
	}
	writePEM(t, filepath.Join(dir, "ca.pem"), "CERTIFICATE", caDER)
	writePEM(t, filepath.Join(dir, "cert.pem"), "CERTIFICATE", leafDER)
	writePEM(t, filepath.Join(dir, "key.pem"), "PRIVATE KEY", keyDER)
}

func runTLSProgram(t *testing.T, exe, name string, env ...string) string {
	t.Helper()
	cmd := exec.Command(exe, "run", "--no-lint", name)
	cmd.Dir = "tls"
	cmd.Env = append(os.Environ(), env...)
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("%s: %v\n%s", name, err, out)
	}
	return string(out)
}

func TestTLS(t *testing.T) {
	if os.Getenv("BIC_INTERP") != "" {
		t.Skip("needs native code (threads and sockets)")
	}
	exe := bic(t)
	t.Run("loopback", func(t *testing.T) {
		dir := t.TempDir()
		makeCerts(t, dir)
		got := runTLSProgram(t, exe, "loopback.bi", "BI_TLS_DIR="+dir)
		if got == "skip: no OpenSSL\n" {
			t.Skip("no OpenSSL on this machine")
		}
		want, _ := os.ReadFile("tls/loopback.out")
		if got != string(want) {
			t.Errorf("output mismatch\n--- got\n%s--- want\n%s", got, want)
		}
	})
	t.Run("nolib", func(t *testing.T) {
		got := runTLSProgram(t, exe, "nolib.bi", "BISMUTH_LIBSSL=/nonexistent/libssl.so")
		want, _ := os.ReadFile("tls/nolib.out")
		if got != string(want) {
			t.Errorf("output mismatch\n--- got\n%s--- want\n%s", got, want)
		}
	})
}

// The TLS programs build for every target, as the ones in run/ do.
func TestTLSCrossBuilds(t *testing.T) {
	for _, f := range []string{"tls/loopback.bi", "tls/nolib.bi"} {
		for _, target := range []string{"windows", "darwin"} {
			crossBuild(t, f, target)
		}
		crossBuildArch(t, f, "linux", "arm64")
	}
}
