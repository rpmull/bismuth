package pe

import (
	"bytes"
	"debug/pe"
	"encoding/binary"
	"encoding/xml"
	"os"
	"os/exec"
	"strings"
	"testing"
	"unicode/utf16"

	"git.philab.io/ryan/bismuth/compiler/elf"
)

// tinyProgram is main returning 0.
func tinyProgram() *elf.Program {
	return &elf.Program{
		Text:    []byte{0x31, 0xc0, 0xc3}, // xor eax, eax; ret
		Symbols: []elf.Symbol{{Name: "main", Section: elf.Text, Size: 3, Func: true}},
		Entry:   "main",
	}
}

// rsrcOf returns the .rsrc section's bytes and RVA, checking that the
// resource data directory points at it.
func rsrcOf(t *testing.T, img []byte) ([]byte, uint32) {
	t.Helper()
	f, err := pe.NewFile(bytes.NewReader(img))
	if err != nil {
		t.Fatal(err)
	}
	s := f.Section(".rsrc")
	if s == nil {
		t.Fatal("no .rsrc section")
	}
	if s.Characteristics != scnInitData|scnRead {
		t.Errorf(".rsrc characteristics %#x", s.Characteristics)
	}
	dd := f.OptionalHeader.(*pe.OptionalHeader64).DataDirectory[dirResource]
	if dd.VirtualAddress != s.VirtualAddress || dd.Size != s.VirtualSize {
		t.Errorf("resource directory %#x+%d, section %#x+%d", dd.VirtualAddress, dd.Size, s.VirtualAddress, s.VirtualSize)
	}
	data, err := s.Data()
	if err != nil {
		t.Fatal(err)
	}
	return data[:s.VirtualSize], s.VirtualAddress
}

// walk reads the resource tree: type -> id -> data, checking each level's
// layout (ids only, ascending, one en-US language per resource).
func walk(t *testing.T, img []byte) map[uint32]map[uint32][]byte {
	sec, rva := rsrcOf(t, img)
	t.Helper()
	le := binary.LittleEndian
	entries := func(off uint32) [][2]uint32 {
		if le.Uint16(sec[off+12:]) != 0 {
			t.Fatalf("named entries at %#x", off)
		}
		n := uint32(le.Uint16(sec[off+14:]))
		var out [][2]uint32
		for i := uint32(0); i < n; i++ {
			e := sec[off+16+8*i:]
			out = append(out, [2]uint32{le.Uint32(e), le.Uint32(e[4:])})
			if i > 0 && out[i][0] <= out[i-1][0] {
				t.Fatalf("entries at %#x out of order", off)
			}
		}
		return out
	}
	tree := map[uint32]map[uint32][]byte{}
	for _, te := range entries(0) {
		if te[1]&0x80000000 == 0 {
			t.Fatalf("type %d: not a directory", te[0])
		}
		tree[te[0]] = map[uint32][]byte{}
		for _, ne := range entries(te[1] &^ 0x80000000) {
			langs := entries(ne[1] &^ 0x80000000)
			if len(langs) != 1 || langs[0][0] != langEnUS || langs[0][1]&0x80000000 != 0 {
				t.Fatalf("type %d id %d: languages %v", te[0], ne[0], langs)
			}
			de := sec[langs[0][1]:]
			drva, size := le.Uint32(de), le.Uint32(de[4:])
			if drva%8 != 0 || drva < rva || drva-rva+size > uint32(len(sec)) {
				t.Fatalf("type %d id %d: data at %#x+%d", te[0], ne[0], drva, size)
			}
			tree[te[0]][ne[0]] = sec[drva-rva : drva-rva+size]
		}
	}
	return tree
}

func TestDefaultManifest(t *testing.T) {
	for _, gui := range []bool{false, true} {
		img, err := LinkWith(tinyProgram(), nil, Config{GUI: gui})
		if err != nil {
			t.Fatal(err)
		}
		tree := walk(t, img)
		if len(tree) != 1 || len(tree[rtManifest]) != 1 {
			t.Fatalf("gui=%v: resources %v, want only the manifest", gui, tree)
		}
		m := string(tree[rtManifest][1])
		if m != Manifest(gui) {
			t.Errorf("gui=%v: manifest differs from Manifest()", gui)
		}
		checkManifest(t, m, gui)
	}
}

// checkManifest parses the manifest as XML and checks its settings.
func checkManifest(t *testing.T, m string, gui bool) {
	t.Helper()
	d := xml.NewDecoder(strings.NewReader(m))
	found := map[string]string{} // element (namespace local) -> text
	var stack []xml.StartElement
	for {
		tok, err := d.Token()
		if err != nil {
			if err.Error() == "EOF" {
				break
			}
			t.Fatalf("manifest is not XML: %v", err)
		}
		switch e := tok.(type) {
		case xml.StartElement:
			stack = append(stack, e)
			key := e.Name.Space + " " + e.Name.Local
			found[key] = ""
			for _, a := range e.Attr {
				found[key+" @"+a.Name.Local] = a.Value
			}
		case xml.CharData:
			if len(stack) > 0 {
				top := stack[len(stack)-1]
				found[top.Name.Space+" "+top.Name.Local] += strings.TrimSpace(string(e))
			}
		case xml.EndElement:
			stack = stack[:len(stack)-1]
		}
	}
	want := map[string]string{
		"urn:schemas-microsoft-com:asm.v1 assembly @manifestVersion":           "1.0",
		"http://schemas.microsoft.com/SMI/2019/WindowsSettings activeCodePage": "UTF-8",
		"http://schemas.microsoft.com/SMI/2016/WindowsSettings longPathAware":  "true",
		"urn:schemas-microsoft-com:compatibility.v1 supportedOS @Id":           "{8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a}",
		"urn:schemas-microsoft-com:asm.v3 requestedExecutionLevel @level":      "asInvoker",
		"urn:schemas-microsoft-com:asm.v3 windowsSettings":                     "",
		"http://schemas.microsoft.com/SMI/2016/WindowsSettings dpiAwareness":   "PerMonitorV2",
		"urn:schemas-microsoft-com:asm.v1 assemblyIdentity @name":              "Microsoft.Windows.Common-Controls",
		"urn:schemas-microsoft-com:asm.v1 assemblyIdentity @version":           "6.0.0.0",
		"urn:schemas-microsoft-com:asm.v1 assemblyIdentity @publicKeyToken":    "6595b64144ccf1df",
	}
	guiOnly := map[string]bool{
		"http://schemas.microsoft.com/SMI/2016/WindowsSettings dpiAwareness": true,
		"urn:schemas-microsoft-com:asm.v1 assemblyIdentity @name":            true,
		"urn:schemas-microsoft-com:asm.v1 assemblyIdentity @version":         true,
		"urn:schemas-microsoft-com:asm.v1 assemblyIdentity @publicKeyToken":  true,
	}
	for k, v := range want {
		got, ok := found[k]
		if guiOnly[k] && !gui {
			if ok {
				t.Errorf("console manifest has %s", k)
			}
			continue
		}
		if !ok || got != v {
			t.Errorf("gui=%v: %s = %q (present %v), want %q", gui, k, got, ok, v)
		}
	}
}

func TestIconAndVersionResources(t *testing.T) {
	// two images: a PNG-looking blob at 256 and a DIB at 16
	png256 := append([]byte("\x89PNG\r\n\x1a\n"), make([]byte, 50)...)
	dib16 := make([]byte, 40+16*16*4+16*4)
	binary.LittleEndian.PutUint32(dib16, 40)
	v, err := ParseVersion("1.2.3")
	if err != nil || v != [4]uint16{1, 2, 3, 0} {
		t.Fatalf("ParseVersion: %v %v", v, err)
	}
	res := &Resources{
		Manifest: "<custom/>",
		Icons:    []IconImage{{16, 16, 32, dib16}, {256, 256, 32, png256}},
		Version: &VersionInfo{FileVersion: v, ProductVersion: [4]uint16{4, 5, 6, 7}, Strings: [][2]string{
			{"CompanyName", "Bismuth"}, {"ProductName", "Ünïcode ✓"}, {"Empty", ""},
		}},
	}
	img, err := LinkWith(tinyProgram(), nil, Config{GUI: true, Resources: res})
	if err != nil {
		t.Fatal(err)
	}
	tree := walk(t, img)
	if string(tree[rtManifest][1]) != "<custom/>" {
		t.Errorf("manifest %q", tree[rtManifest][1])
	}
	if !bytes.Equal(tree[rtIcon][1], dib16) || !bytes.Equal(tree[rtIcon][2], png256) {
		t.Error("icon images differ")
	}
	g := tree[rtGroupIcon][1]
	le := binary.LittleEndian
	if len(g) != 6+14*2 || le.Uint16(g[2:]) != 1 || le.Uint16(g[4:]) != 2 {
		t.Fatalf("group icon header % x", g)
	}
	for i, want := range []struct {
		w    byte
		size int
	}{{16, len(dib16)}, {0, len(png256)}} {
		e := g[6+14*i:]
		if e[0] != want.w || e[1] != want.w || le.Uint16(e[4:]) != 1 || le.Uint16(e[6:]) != 32 ||
			int(le.Uint32(e[8:])) != want.size || le.Uint16(e[12:]) != uint16(i+1) {
			t.Errorf("group entry %d: % x", i, e[:14])
		}
	}

	// VS_VERSIONINFO, read back block by block
	vi := tree[rtVersion][1]
	root := readBlock(t, vi)
	if root.key != "VS_VERSION_INFO" || len(root.value) != 52 || root.length != len(vi) {
		t.Fatalf("root block %q, value %d bytes, length %d of %d", root.key, len(root.value), root.length, len(vi))
	}
	f := root.value
	if le.Uint32(f) != 0xfeef04bd || le.Uint32(f[8:]) != 1<<16|2 || le.Uint32(f[12:]) != 3<<16 ||
		le.Uint32(f[16:]) != 4<<16|5 || le.Uint32(f[20:]) != 6<<16|7 || le.Uint32(f[32:]) != 0x40004 || le.Uint32(f[36:]) != 1 {
		t.Errorf("fixed file info % x", f)
	}
	if len(root.children) != 2 || root.children[0].key != "StringFileInfo" || root.children[1].key != "VarFileInfo" {
		t.Fatalf("children %v", root.children)
	}
	table := root.children[0].children[0]
	if table.key != "040904B0" || len(table.children) != 3 {
		t.Fatalf("string table %q with %d strings", table.key, len(table.children))
	}
	for i, kv := range res.Version.Strings {
		s := table.children[i]
		if s.key != kv[0] || s.text != kv[1] || s.valueLen != len(utf16.Encode([]rune(kv[1])))+1 || s.typ != 1 {
			t.Errorf("string %d: %q = %q (%d units, type %d)", i, s.key, s.text, s.valueLen, s.typ)
		}
	}
	tr := root.children[1].children[0]
	if tr.key != "Translation" || !bytes.Equal(tr.value, []byte{0x09, 0x04, 0xb0, 0x04}) {
		t.Errorf("translation %q % x", tr.key, tr.value)
	}

	// llvm-readobj reads the same tree, when it is installed
	if _, err := exec.LookPath("llvm-readobj"); err == nil {
		exe := t.TempDir() + "/r.exe"
		os.WriteFile(exe, img, 0o644)
		out, err := exec.Command("llvm-readobj", "--coff-resources", exe).CombinedOutput()
		if err != nil {
			t.Fatalf("llvm-readobj: %v\n%s", err, out)
		}
		for _, want := range []string{"Total Number of Resources: 5", "Type: ICON (ID 3)", "Type: GROUP_ICON (ID 14)", "Type: VERSIONINFO (ID 16)", "Type: MANIFEST (ID 24)", "Language: (ID 1033)"} {
			if !strings.Contains(string(out), want) {
				t.Errorf("llvm-readobj: no %q in\n%s", want, out)
			}
		}
	}
}

type vblockRead struct {
	length, valueLen, typ int
	key                   string
	value                 []byte
	text                  string
	children              []vblockRead
}

// readBlock decodes one version-information block at the start of b.
func readBlock(t *testing.T, b []byte) vblockRead {
	t.Helper()
	le := binary.LittleEndian
	v := vblockRead{length: int(le.Uint16(b)), valueLen: int(le.Uint16(b[2:])), typ: int(le.Uint16(b[4:]))}
	if v.length > len(b) || v.length < 6 {
		t.Fatalf("block length %d of %d", v.length, len(b))
	}
	b = b[:v.length]
	p := 6
	var key []uint16
	for le.Uint16(b[p:]) != 0 {
		key = append(key, le.Uint16(b[p:]))
		p += 2
	}
	p += 2
	v.key = string(utf16.Decode(key))
	p = (p + 3) &^ 3
	n := v.valueLen
	if v.typ == 1 {
		n *= 2
	}
	if p+n > len(b) {
		t.Fatalf("%s: value of %d bytes overruns the block", v.key, n)
	}
	v.value = b[p : p+n]
	if v.typ == 1 && n > 0 {
		var u []uint16
		for i := 0; i+2 < n; i += 2 { // without the terminating NUL
			u = append(u, le.Uint16(v.value[i:]))
		}
		v.text = string(utf16.Decode(u))
		if le.Uint16(v.value[n-2:]) != 0 {
			t.Errorf("%s: value not NUL-terminated", v.key)
		}
	}
	p += n
	for {
		p = (p + 3) &^ 3
		if p >= len(b) {
			break
		}
		c := readBlock(t, b[p:])
		v.children = append(v.children, c)
		p += c.length
	}
	return v
}

func TestParseICO(t *testing.T) {
	data, err := os.ReadFile("../../install/assets/bismuth.ico")
	if err != nil {
		t.Fatal(err)
	}
	imgs, err := ParseICO(data)
	if err != nil {
		t.Fatal(err)
	}
	var sizes []int
	for _, im := range imgs {
		sizes = append(sizes, im.Width)
		if im.BitCount != 32 || im.Width != im.Height {
			t.Errorf("image %+v", im)
		}
	}
	if len(sizes) != 5 || sizes[0] != 16 || sizes[4] != 256 {
		t.Errorf("sizes %v", sizes)
	}
	if _, err := ParseICO([]byte("not an icon")); err == nil {
		t.Error("ParseICO accepted garbage")
	}
	for _, bad := range []string{"", "1.2.3.4.5", "1.x", "70000"} {
		if _, err := ParseVersion(bad); err == nil {
			t.Errorf("ParseVersion(%q) succeeded", bad)
		}
	}
}
