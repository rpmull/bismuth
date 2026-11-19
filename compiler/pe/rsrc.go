package pe

// The .rsrc section: Win32 resources. Every executable bic writes carries
// an application manifest (RT_MANIFEST 1); a program can add an icon
// (RT_ICON images and the RT_GROUP_ICON 1 directory that Explorer, the
// taskbar and LoadIconW read) and version information (RT_VERSION 1, the
// Details tab of a file's Properties).
//
// The section is a three-level directory tree (type, name, language) of
// IMAGE_RESOURCE_DIRECTORY tables, then IMAGE_RESOURCE_DATA_ENTRY records,
// then the data. Directory offsets are relative to the section; data
// entries hold RVAs. Every resource here is numbered (no string names)
// and in one language, en-US.

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"sort"
	"strconv"
	"strings"
	"unicode/utf16"
)

const (
	rtIcon      = 3
	rtGroupIcon = 14
	rtVersion   = 16
	rtManifest  = 24
	langEnUS    = 0x0409
	dirResource = 2
)

// Resources are the contents of the .rsrc section.
type Resources struct {
	// Manifest is the application manifest (XML). Empty means the default
	// manifest for the subsystem (see Manifest).
	Manifest string
	// Icons are the images of the program's icon, smallest first by
	// convention; nil for none.
	Icons []IconImage
	// Version is the version information; nil for none.
	Version *VersionInfo
}

// IconImage is one image of an icon as a .ico file stores it: a PNG
// (Windows Vista and later read those) or a DIB (a BITMAPINFOHEADER with
// doubled height, the pixels bottom-up, then a 1-bit AND mask).
type IconImage struct {
	Width, Height int // 1..256
	BitCount      int // bits per pixel (32 for PNG and BGRA images)
	Data          []byte
}

// VersionInfo is a VS_VERSIONINFO resource: the fixed file and product
// versions, and en-US strings such as ProductName and CompanyName.
type VersionInfo struct {
	FileVersion    [4]uint16
	ProductVersion [4]uint16
	Strings        [][2]string // name, value: written in this order
}

// Manifest returns the default application manifest. Every program gets
// the UTF-8 active code page (Windows 10 1903 and later), so the C
// runtime's narrow argv, environment and file names, which std uses, are
// UTF-8 as on Linux and macOS; long path awareness; Windows 10 as its
// supported OS; and asInvoker, so Windows never guesses that it needs
// elevation. A GUI program also gets per-monitor-v2 DPI awareness (sizes
// in physical pixels, no bitmap scaling) and common controls version 6
// (themed message boxes and dialogs).
func Manifest(gui bool) string {
	var b strings.Builder
	b.WriteString(`<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
  <compatibility xmlns="urn:schemas-microsoft-com:compatibility.v1">
    <application>
      <supportedOS Id="{8e0f7a12-bfb3-4fe8-b9a5-48fd50a15a9a}"/>
    </application>
  </compatibility>
  <asmv3:application xmlns:asmv3="urn:schemas-microsoft-com:asm.v3">
    <asmv3:windowsSettings>
      <activeCodePage xmlns="http://schemas.microsoft.com/SMI/2019/WindowsSettings">UTF-8</activeCodePage>
      <longPathAware xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">true</longPathAware>
`)
	if gui {
		b.WriteString(`      <dpiAware xmlns="http://schemas.microsoft.com/SMI/2005/WindowsSettings">true</dpiAware>
      <dpiAwareness xmlns="http://schemas.microsoft.com/SMI/2016/WindowsSettings">PerMonitorV2</dpiAwareness>
`)
	}
	b.WriteString(`    </asmv3:windowsSettings>
  </asmv3:application>
  <asmv3:trustInfo xmlns:asmv3="urn:schemas-microsoft-com:asm.v3">
    <asmv3:security>
      <asmv3:requestedPrivileges>
        <asmv3:requestedExecutionLevel level="asInvoker" uiAccess="false"/>
      </asmv3:requestedPrivileges>
    </asmv3:security>
  </asmv3:trustInfo>
`)
	if gui {
		b.WriteString(`  <dependency>
    <dependentAssembly>
      <assemblyIdentity type="win32" name="Microsoft.Windows.Common-Controls" version="6.0.0.0" processorArchitecture="*" publicKeyToken="6595b64144ccf1df" language="*"/>
    </dependentAssembly>
  </dependency>
`)
	}
	b.WriteString("</assembly>\n")
	return b.String()
}

// ParseVersion reads a version such as "1.2" or "1.2.3.4" (at most four
// numbers, each up to 65535; missing ones are 0).
func ParseVersion(s string) ([4]uint16, error) {
	var v [4]uint16
	parts := strings.Split(s, ".")
	if s == "" || len(parts) > 4 {
		return v, fmt.Errorf("version %q: want up to four numbers separated by dots, such as 1.2.3", s)
	}
	for i, p := range parts {
		n, err := strconv.ParseUint(p, 10, 16)
		if err != nil {
			return v, fmt.Errorf("version %q: %q is not a number from 0 to 65535", s, p)
		}
		v[i] = uint16(n)
	}
	return v, nil
}

// ParseICO splits a .ico file into its images.
func ParseICO(data []byte) ([]IconImage, error) {
	le := binary.LittleEndian
	if len(data) < 6 || le.Uint16(data[0:]) != 0 || le.Uint16(data[2:]) != 1 {
		return nil, fmt.Errorf("not a .ico file")
	}
	n := int(le.Uint16(data[4:]))
	if n == 0 || len(data) < 6+16*n {
		return nil, fmt.Errorf("truncated .ico file")
	}
	var out []IconImage
	for i := 0; i < n; i++ {
		e := data[6+16*i:]
		size, off := le.Uint32(e[8:]), le.Uint32(e[12:])
		if uint64(off)+uint64(size) > uint64(len(data)) || size == 0 {
			return nil, fmt.Errorf(".ico image %d lies outside the file", i)
		}
		w, h := int(e[0]), int(e[1])
		if w == 0 {
			w = 256
		}
		if h == 0 {
			h = 256
		}
		bits := int(le.Uint16(e[6:]))
		img := data[off : off+size]
		if bits == 0 {
			bits = 32
			if size >= 16 && le.Uint32(img[0:]) == 40 {
				bits = int(le.Uint16(img[14:]))
			}
		}
		out = append(out, IconImage{Width: w, Height: h, BitCount: bits, Data: img})
	}
	return out, nil
}

// resource is one numbered resource of a type.
type resource struct {
	id   uint16
	data []byte
}

// buildRsrc lays out the .rsrc section for the RVA it will load at.
func buildRsrc(r *Resources, rva int64) ([]byte, error) {
	types := map[uint16][]resource{}
	if r.Manifest != "" {
		types[rtManifest] = []resource{{1, []byte(r.Manifest)}}
	}
	if len(r.Icons) > 0 {
		if len(r.Icons) > 0xfff0 {
			return nil, fmt.Errorf("pe: too many icon images")
		}
		var g bytes.Buffer // GRPICONDIR: the .ico header with resource ids for offsets
		le := binary.LittleEndian
		binary.Write(&g, le, [3]uint16{0, 1, uint16(len(r.Icons))})
		for i, im := range r.Icons {
			if im.Width < 1 || im.Width > 256 || im.Height < 1 || im.Height > 256 {
				return nil, fmt.Errorf("pe: icon image of %dx%d (1 to 256 pixels a side)", im.Width, im.Height)
			}
			id := uint16(i + 1)
			types[rtIcon] = append(types[rtIcon], resource{id, im.Data})
			g.WriteByte(byte(im.Width)) // 256 is written as 0
			g.WriteByte(byte(im.Height))
			g.WriteByte(0) // colour count: 0 for 8 bits and more
			g.WriteByte(0)
			binary.Write(&g, le, uint16(1)) // planes
			binary.Write(&g, le, uint16(im.BitCount))
			binary.Write(&g, le, uint32(len(im.Data)))
			binary.Write(&g, le, id)
		}
		types[rtGroupIcon] = []resource{{1, g.Bytes()}}
	}
	if r.Version != nil {
		types[rtVersion] = []resource{{1, versionInfo(r.Version)}}
	}
	if len(types) == 0 {
		return nil, nil
	}
	var typeIDs []int
	nres := 0
	for t, rs := range types {
		typeIDs = append(typeIDs, int(t))
		sort.Slice(rs, func(i, j int) bool { return rs[i].id < rs[j].id })
		nres += len(rs)
	}
	sort.Ints(typeIDs)

	// Offsets: the root, one table per type, one per resource (its
	// languages), then the data entries, then the data.
	dirSize := func(n int) int { return 16 + 8*n }
	off := dirSize(len(typeIDs))
	typeDir := map[uint16]int{}
	for _, t := range typeIDs {
		typeDir[uint16(t)] = off
		off += dirSize(len(types[uint16(t)]))
	}
	langDir := map[[2]uint16]int{}
	for _, t := range typeIDs {
		for _, res := range types[uint16(t)] {
			langDir[[2]uint16{uint16(t), res.id}] = off
			off += dirSize(1)
		}
	}
	dataEntry := map[[2]uint16]int{}
	for _, t := range typeIDs {
		for _, res := range types[uint16(t)] {
			dataEntry[[2]uint16{uint16(t), res.id}] = off
			off += 16
		}
	}
	dataOff := map[[2]uint16]int{}
	for _, t := range typeIDs {
		for _, res := range types[uint16(t)] {
			off = (off + 7) &^ 7
			dataOff[[2]uint16{uint16(t), res.id}] = off
			off += len(res.data)
		}
	}

	out := make([]byte, off)
	le := binary.LittleEndian
	dir := func(at int, ids []uint16, targets []int, subdir bool) {
		// characteristics, time stamp, major and minor version: 0
		le.PutUint16(out[at+14:], uint16(len(ids))) // all entries are ids
		for i, id := range ids {
			e := out[at+16+8*i:]
			le.PutUint32(e[0:], uint32(id))
			t := uint32(targets[i])
			if subdir {
				t |= 0x80000000
			}
			le.PutUint32(e[4:], t)
		}
	}
	var rootIDs []uint16
	var rootTargets []int
	for _, t := range typeIDs {
		rootIDs = append(rootIDs, uint16(t))
		rootTargets = append(rootTargets, typeDir[uint16(t)])
	}
	dir(0, rootIDs, rootTargets, true)
	for _, t := range typeIDs {
		var ids []uint16
		var targets []int
		for _, res := range types[uint16(t)] {
			k := [2]uint16{uint16(t), res.id}
			ids = append(ids, res.id)
			targets = append(targets, langDir[k])
			dir(langDir[k], []uint16{langEnUS}, []int{dataEntry[k]}, false)
			e := out[dataEntry[k]:]
			le.PutUint32(e[0:], uint32(rva+int64(dataOff[k])))
			le.PutUint32(e[4:], uint32(len(res.data)))
			copy(out[dataOff[k]:], res.data)
		}
		dir(typeDir[uint16(t)], ids, targets, true)
	}
	return out, nil
}

// versionInfo encodes a VS_VERSIONINFO block: the fixed-size
// VS_FIXEDFILEINFO, a StringFileInfo with one en-US Unicode string table,
// and a VarFileInfo naming that translation. Each block is wLength,
// wValueLength, wType (1 for text), a UTF-16 key, padding to 4 bytes, the
// value, padding, then its children.
func versionInfo(v *VersionInfo) []byte {
	le := binary.LittleEndian
	var fixed bytes.Buffer
	ms := func(x [4]uint16) uint32 { return uint32(x[0])<<16 | uint32(x[1]) }
	ls := func(x [4]uint16) uint32 { return uint32(x[2])<<16 | uint32(x[3]) }
	binary.Write(&fixed, le, [13]uint32{
		0xfeef04bd, 0x00010000, // signature, structure version
		ms(v.FileVersion), ls(v.FileVersion),
		ms(v.ProductVersion), ls(v.ProductVersion),
		0x3f, 0, // flags mask, flags
		0x00040004, // VOS_NT_WINDOWS32
		1,          // VFT_APP
		0, 0, 0,    // subtype, date
	})
	var strs []vblock
	for _, kv := range v.Strings {
		val := utf16le(kv[1] + "\x00")
		strs = append(strs, vblock{key: kv[0], value: val, valueLen: len(val) / 2, text: true})
	}
	root := vblock{key: "VS_VERSION_INFO", value: fixed.Bytes(), valueLen: fixed.Len(), children: []vblock{
		{key: "StringFileInfo", text: true, children: []vblock{
			{key: "040904B0", text: true, children: strs}, // en-US, UTF-16
		}},
		{key: "VarFileInfo", text: true, children: []vblock{
			{key: "Translation", value: []byte{0x09, 0x04, 0xb0, 0x04}, valueLen: 4},
		}},
	}}
	var b bytes.Buffer
	root.write(&b)
	return b.Bytes()
}

type vblock struct {
	key      string
	value    []byte
	valueLen int // in bytes for binary values, in UTF-16 units for text
	text     bool
	children []vblock
}

func (v *vblock) write(b *bytes.Buffer) {
	pad := func() {
		for b.Len()%4 != 0 {
			b.WriteByte(0)
		}
	}
	pad()
	start := b.Len()
	b.Write(make([]byte, 6))
	b.Write(utf16le(v.key + "\x00"))
	pad()
	b.Write(v.value)
	for i := range v.children {
		v.children[i].write(b)
	}
	out := b.Bytes()
	le := binary.LittleEndian
	le.PutUint16(out[start:], uint16(b.Len()-start))
	le.PutUint16(out[start+2:], uint16(v.valueLen))
	if v.text {
		le.PutUint16(out[start+4:], 1)
	}
}

func utf16le(s string) []byte {
	u := utf16.Encode([]rune(s))
	out := make([]byte, 2*len(u))
	for i, c := range u {
		binary.LittleEndian.PutUint16(out[2*i:], c)
	}
	return out
}
