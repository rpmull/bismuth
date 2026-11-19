package macho

import (
	"bytes"
	"crypto/sha1"
	"crypto/sha256"
	"debug/macho"
	"encoding/base64"
	"encoding/binary"
	"encoding/xml"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"git.philab.io/ryan/bismuth/compiler/elf"
)

func tinyImage(t *testing.T) []byte {
	t.Helper()
	p := &elf.Program{
		Text:    []byte{0x31, 0xc0, 0xc3}, // xor eax, eax; ret
		Symbols: []elf.Symbol{{Name: "main", Section: elf.Text, Size: 3, Func: true}},
		Entry:   "main",
	}
	img, err := Link(p, nil, nil, "Demo")
	if err != nil {
		t.Fatal(err)
	}
	return img
}

// plistValues reads a property list's top-level dict as key -> text of
// the value element (for <true/>, "true"; for <data>, the base64), and
// fails on XML that isn't well formed.
func plistValues(t *testing.T, data []byte) map[string]string {
	t.Helper()
	d := xml.NewDecoder(bytes.NewReader(data))
	d.Strict = true
	out := map[string]string{}
	var key, text string
	depth := 0
	for {
		tok, err := d.Token()
		if err == io.EOF {
			break
		}
		if err != nil {
			t.Fatalf("not XML: %v", err)
		}
		switch e := tok.(type) {
		case xml.StartElement:
			depth++
			text = ""
			if depth == 3 && e.Name.Local != "key" && key != "" {
				if e.Name.Local == "true" || e.Name.Local == "false" {
					out[key] = e.Name.Local
				}
			}
		case xml.CharData:
			text += string(e)
		case xml.EndElement:
			if depth == 3 {
				if e.Name.Local == "key" {
					key = text
				} else if _, ok := out[key]; !ok {
					out[key] = strings.TrimSpace(text)
				}
			}
			depth--
		}
	}
	return out
}

func TestInfoPlist(t *testing.T) {
	b := &Bundle{Name: "Demo & Co", Executable: "Demo", ID: "com.example.demo", Version: "1.2.3", Copyright: "© 2026 <me>", Icon: []byte("icns")}
	v := plistValues(t, b.InfoPlist())
	want := map[string]string{
		"CFBundleName":               "Demo & Co",
		"CFBundleExecutable":         "Demo",
		"CFBundleIdentifier":         "com.example.demo",
		"CFBundlePackageType":        "APPL",
		"CFBundleShortVersionString": "1.2.3",
		"CFBundleVersion":            "1.2.3",
		"CFBundleIconFile":           "AppIcon",
		"NSHighResolutionCapable":    "true",
		"NSHumanReadableCopyright":   "© 2026 <me>",
		"NSPrincipalClass":           "NSApplication",
		"LSMinimumSystemVersion":     "10.15",
	}
	for k, w := range want {
		if v[k] != w {
			t.Errorf("%s = %q, want %q", k, v[k], w)
		}
	}
	b.Icon, b.Copyright = nil, ""
	v = plistValues(t, b.InfoPlist())
	if _, ok := v["CFBundleIconFile"]; ok {
		t.Error("CFBundleIconFile without an icon")
	}
	// python's plistlib is a second, independent reader
	if py, err := exec.LookPath("python3"); err == nil {
		dir := t.TempDir()
		os.WriteFile(filepath.Join(dir, "Info.plist"), b.InfoPlist(), 0o644)
		os.WriteFile(filepath.Join(dir, "CodeResources"), CodeResources(map[string][]byte{"Resources/a b.txt": []byte("x")}), 0o644)
		out, err := exec.Command(py, "-I", "-c", `import plistlib, sys
for f in sys.argv[1:]:
    d = plistlib.load(open(f, 'rb'))
    print(sorted(d))`, filepath.Join(dir, "Info.plist"), filepath.Join(dir, "CodeResources")).CombinedOutput()
		if err != nil {
			t.Fatalf("plistlib: %v\n%s", err, out)
		}
		if !strings.Contains(string(out), "'CFBundleIdentifier'") || !strings.Contains(string(out), "['files', 'files2', 'rules', 'rules2']") {
			t.Errorf("plistlib read:\n%s", out)
		}
	}
}

func TestBundleSignature(t *testing.T) {
	img := tinyImage(t)
	icns := []byte("icns\x00\x00\x00\x08")
	b := &Bundle{Name: "Demo", Executable: "Demo", ID: "com.example.demo", Version: "1.0", Icon: icns}
	files, err := b.Files(img)
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for n := range files {
		names = append(names, n)
	}
	for _, n := range []string{"Contents/Info.plist", "Contents/MacOS/Demo", "Contents/Resources/AppIcon.icns", "Contents/_CodeSignature/CodeResources"} {
		if files[n] == nil {
			t.Errorf("no %s in %v", n, names)
		}
	}
	if len(files) != 4 {
		t.Errorf("files %v", names)
	}
	exe := files["Contents/MacOS/Demo"]
	info := files["Contents/Info.plist"]
	cr := files["Contents/_CodeSignature/CodeResources"]

	// the code before the signature is the linker's, but for the sizes
	mf, err := macho.NewFile(bytes.NewReader(exe))
	if err != nil {
		t.Fatal(err)
	}
	le, be := binary.LittleEndian, binary.BigEndian
	var sigOff, sigSize uint32
	for _, l := range mf.Loads {
		raw := l.Raw()
		if le.Uint32(raw) == lcCodeSig {
			sigOff, sigSize = le.Uint32(raw[8:]), le.Uint32(raw[12:])
		}
	}
	if sigOff == 0 || int(sigOff+sigSize) != len(exe) {
		t.Fatalf("signature at %d+%d in %d bytes", sigOff, sigSize, len(exe))
	}
	link := mf.Segment("__LINKEDIT")
	if link.Offset+link.Filesz != uint64(len(exe)) || link.Memsz < link.Filesz || link.Memsz%pageSize != 0 {
		t.Errorf("__LINKEDIT %d+%d (vm %d) in %d bytes", link.Offset, link.Filesz, link.Memsz, len(exe))
	}
	if len(img) < int(sigOff) {
		t.Fatal("the bundle's executable is longer before its signature")
	}

	sb := exe[sigOff:]
	if be.Uint32(sb) != csMagicEmbedded || be.Uint32(sb[4:]) != sigSize || be.Uint32(sb[8:]) != 3 {
		t.Fatalf("superblob % x", sb[:12])
	}
	blobs := map[uint32][]byte{}
	for i := 0; i < 3; i++ {
		typ, off := be.Uint32(sb[12+8*i:]), be.Uint32(sb[16+8*i:])
		blobs[typ] = sb[off : off+be.Uint32(sb[off+4:])]
	}
	if !bytes.Equal(blobs[csSlotRequirements], emptyRequirements) {
		t.Errorf("requirements % x", blobs[csSlotRequirements])
	}
	if w := blobs[csSlotSignature]; be.Uint32(w) != csMagicBlobWrapper || len(w) != 8 {
		t.Errorf("signature blob % x", w)
	}
	cd := blobs[csSlotCodeDir]
	hashOff, identOff := be.Uint32(cd[16:]), be.Uint32(cd[20:])
	nSpecial, nCode, limit := be.Uint32(cd[24:]), be.Uint32(cd[28:]), be.Uint32(cd[32:])
	if be.Uint32(cd) != csMagicCodeDir || be.Uint32(cd[8:]) != csVersion || be.Uint32(cd[12:]) != csAdhoc {
		t.Errorf("code directory magic/version/flags % x", cd[:16])
	}
	if id := string(cd[identOff : int(identOff)+len(b.ID)]); id != b.ID || cd[int(identOff)+len(b.ID)] != 0 {
		t.Errorf("identifier %q", id)
	}
	if nSpecial != 3 || limit != sigOff || cd[36] != 32 || cd[37] != csHashSHA256 || cd[39] != csPageBits {
		t.Errorf("special %d, limit %d, hash %d/%d, page bits %d", nSpecial, limit, cd[36], cd[37], cd[39])
	}
	textSeg := mf.Segment("__TEXT")
	if be.Uint64(cd[64:]) != 0 || be.Uint64(cd[72:]) != textSeg.Filesz || be.Uint64(cd[80:]) != csExecSegMainBin {
		t.Errorf("exec segment % x", cd[64:88])
	}
	slot := func(n uint32) []byte { return cd[hashOff-32*n : hashOff-32*(n-1)] }
	for n, d := range map[uint32][]byte{csSlotInfo: info, csSlotRequirements: emptyRequirements, csSlotResources: cr} {
		if sum := sha256.Sum256(d); !bytes.Equal(slot(n), sum[:]) {
			t.Errorf("special slot %d hash", n)
		}
	}
	for i := uint32(0); i < nCode; i++ {
		end := min((i+1)*csPageSize, limit)
		if sum := sha256.Sum256(exe[i*csPageSize : end]); !bytes.Equal(cd[hashOff+32*i:hashOff+32*i+32], sum[:]) {
			t.Fatalf("page %d hash", i)
		}
	}
	if nCode != (limit+csPageSize-1)/csPageSize {
		t.Errorf("%d code hashes for %d bytes", nCode, limit)
	}

	// CodeResources seals the icon: SHA-1 in files, SHA-1 and SHA-256 in files2
	h1, h2 := sha1.Sum(icns), sha256.Sum256(icns)
	s := string(cr)
	plistValues(t, cr)
	for _, want := range []string{
		"<key>Resources/AppIcon.icns</key>\n\t\t<data>\n\t\t" + base64.StdEncoding.EncodeToString(h1[:]),
		"<key>hash2</key>\n\t\t\t<data>\n\t\t\t" + base64.StdEncoding.EncodeToString(h2[:]),
		"<key>rules2</key>",
	} {
		if !strings.Contains(s, want) {
			t.Errorf("CodeResources lacks %q", want)
		}
	}
	if strings.Contains(s, "<key>Info.plist</key>") || strings.Contains(s, "<key>MacOS/") {
		t.Error("CodeResources seals Info.plist or the executable")
	}

	// llvm-objdump reads the result, when it is installed
	if _, err := exec.LookPath("llvm-objdump"); err == nil {
		f := filepath.Join(t.TempDir(), "Demo")
		os.WriteFile(f, exe, 0o755)
		out, err := exec.Command("llvm-objdump", "--macho", "--private-headers", f).CombinedOutput()
		if err != nil || !strings.Contains(string(out), "LC_CODE_SIGNATURE") {
			t.Errorf("llvm-objdump: %v\n%s", err, out)
		}
	}
}

func TestSignBundleRejects(t *testing.T) {
	if _, err := SignBundle([]byte("not mach-o at all, really not"), "x", nil, nil); err == nil {
		t.Error("signed garbage")
	}
	img := tinyImage(t)
	if _, err := SignBundle(img[:len(img)-1], "x", nil, nil); err == nil {
		t.Error("signed an image whose signature is cut short")
	}
}
