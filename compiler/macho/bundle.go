package macho

// .app bundles. A bundle is a directory:
//
//	Name.app/Contents/Info.plist                  bundle id, version, icon...
//	Name.app/Contents/MacOS/Name                  the executable
//	Name.app/Contents/Resources/AppIcon.icns      the icon, if any
//	Name.app/Contents/_CodeSignature/CodeResources  hashes of the resources
//
// and its signature is the main executable's: an ad-hoc signature as
// `codesign --sign - Name.app` writes it binds the bundle in through the
// CodeDirectory's special slots, the hash of Info.plist (slot 1), of the
// requirements blob (2) and of CodeResources (3), which lists every other
// file's hash. The executable bic links is linker-signed for its own file
// name; SignBundle replaces that signature with the bundle's.

import (
	"bytes"
	"crypto/sha1"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"fmt"
	"html"
	"sort"
	"strings"
)

const (
	csMagicRequirements = 0xfade0c01
	csMagicBlobWrapper  = 0xfade0b01
	csSlotInfo          = 1
	csSlotRequirements  = 2
	csSlotResources     = 3
	csSlotSignature     = 0x10000
)

// Bundle describes an .app bundle.
type Bundle struct {
	Name       string // CFBundleName: the name in the menu bar, at most 15 characters by convention
	Executable string // CFBundleExecutable: the file in Contents/MacOS
	ID         string // CFBundleIdentifier, reverse DNS: com.example.app
	Version    string // CFBundleShortVersionString and CFBundleVersion
	Copyright  string // NSHumanReadableCopyright; may be empty
	Icon       []byte // the .icns file, Resources/AppIcon.icns; nil for none
}

// InfoPlist returns Contents/Info.plist.
func (b *Bundle) InfoPlist() []byte {
	var s strings.Builder
	s.WriteString(plistHeader)
	s.WriteString("<dict>\n")
	str := func(k, v string) {
		fmt.Fprintf(&s, "\t<key>%s</key>\n\t<string>%s</string>\n", k, html.EscapeString(v))
	}
	str("CFBundleDevelopmentRegion", "en")
	str("CFBundleDisplayName", b.Name)
	str("CFBundleExecutable", b.Executable)
	if b.Icon != nil {
		str("CFBundleIconFile", "AppIcon")
	}
	str("CFBundleIdentifier", b.ID)
	str("CFBundleInfoDictionaryVersion", "6.0")
	str("CFBundleName", b.Name)
	str("CFBundlePackageType", "APPL")
	str("CFBundleShortVersionString", b.Version)
	s.WriteString("\t<key>CFBundleSupportedPlatforms</key>\n\t<array>\n\t\t<string>MacOSX</string>\n\t</array>\n")
	str("CFBundleVersion", b.Version)
	str("LSMinimumSystemVersion", "10.15")
	s.WriteString("\t<key>NSHighResolutionCapable</key>\n\t<true/>\n")
	if b.Copyright != "" {
		str("NSHumanReadableCopyright", b.Copyright)
	}
	str("NSPrincipalClass", "NSApplication")
	s.WriteString("\t<key>NSSupportsAutomaticGraphicsSwitching</key>\n\t<true/>\n")
	s.WriteString("</dict>\n</plist>\n")
	return []byte(s.String())
}

const plistHeader = `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
`

// Files returns the bundle's files, by path below Name.app, for an
// executable as Link wrote it: Info.plist, the resources, CodeResources
// and the executable signed for the bundle.
func (b *Bundle) Files(exe []byte) (map[string][]byte, error) {
	res := map[string][]byte{} // below Contents/, sealed by CodeResources
	if b.Icon != nil {
		res["Resources/AppIcon.icns"] = b.Icon
	}
	info := b.InfoPlist()
	cr := CodeResources(res)
	signed, err := SignBundle(exe, b.ID, info, cr)
	if err != nil {
		return nil, err
	}
	files := map[string][]byte{
		"Contents/Info.plist":                   info,
		"Contents/MacOS/" + b.Executable:        signed,
		"Contents/_CodeSignature/CodeResources": cr,
	}
	for p, d := range res {
		files["Contents/"+p] = d
	}
	return files, nil
}

// CodeResources returns _CodeSignature/CodeResources sealing files (paths
// relative to Contents/; neither Info.plist, whose hash is special slot 1,
// nor the main executable nor _CodeSignature itself). It has codesign's
// default rules: "files" (version 1, SHA-1, Resources/ only) and "files2"
// (SHA-1 and SHA-256 of everything else).
func CodeResources(files map[string][]byte) []byte {
	var names []string
	for n := range files {
		names = append(names, n)
	}
	sort.Strings(names)
	var s strings.Builder
	s.WriteString(plistHeader)
	s.WriteString("<dict>\n\t<key>files</key>\n\t<dict>\n")
	for _, n := range names {
		if !strings.HasPrefix(n, "Resources/") {
			continue
		}
		h := sha1.Sum(files[n])
		fmt.Fprintf(&s, "\t\t<key>%s</key>\n\t\t<data>\n\t\t%s\n\t\t</data>\n", html.EscapeString(n), base64.StdEncoding.EncodeToString(h[:]))
	}
	s.WriteString("\t</dict>\n\t<key>files2</key>\n\t<dict>\n")
	for _, n := range names {
		h1 := sha1.Sum(files[n])
		h2 := sha256.Sum256(files[n])
		fmt.Fprintf(&s, "\t\t<key>%s</key>\n\t\t<dict>\n\t\t\t<key>hash</key>\n\t\t\t<data>\n\t\t\t%s\n\t\t\t</data>\n\t\t\t<key>hash2</key>\n\t\t\t<data>\n\t\t\t%s\n\t\t\t</data>\n\t\t</dict>\n",
			html.EscapeString(n), base64.StdEncoding.EncodeToString(h1[:]), base64.StdEncoding.EncodeToString(h2[:]))
	}
	s.WriteString("\t</dict>\n")
	s.WriteString(codeResourceRules)
	s.WriteString("</dict>\n</plist>\n")
	return []byte(s.String())
}

// codeResourceRules are codesign's defaults for an application bundle.
const codeResourceRules = `	<key>rules</key>
	<dict>
		<key>^Resources/</key>
		<true/>
		<key>^Resources/.*\.lproj/</key>
		<dict>
			<key>optional</key>
			<true/>
			<key>weight</key>
			<real>1000</real>
		</dict>
		<key>^Resources/.*\.lproj/locversion.plist$</key>
		<dict>
			<key>omit</key>
			<true/>
			<key>weight</key>
			<real>1100</real>
		</dict>
		<key>^Resources/Base\.lproj/</key>
		<dict>
			<key>weight</key>
			<real>1010</real>
		</dict>
		<key>^version.plist$</key>
		<true/>
	</dict>
	<key>rules2</key>
	<dict>
		<key>.*\.dSYM($|/)</key>
		<dict>
			<key>weight</key>
			<real>11</real>
		</dict>
		<key>^(.*/)?\.DS_Store$</key>
		<dict>
			<key>omit</key>
			<true/>
			<key>weight</key>
			<real>2000</real>
		</dict>
		<key>^(Frameworks|SharedFrameworks|PlugIns|Plug-ins|XPCServices|Helpers|MacOS|Library/(Automator|Spotlight|LoginItems))/</key>
		<dict>
			<key>nested</key>
			<true/>
			<key>weight</key>
			<real>10</real>
		</dict>
		<key>^.*</key>
		<true/>
		<key>^Info\.plist$</key>
		<dict>
			<key>omit</key>
			<true/>
			<key>weight</key>
			<real>20</real>
		</dict>
		<key>^PkgInfo$</key>
		<dict>
			<key>omit</key>
			<true/>
			<key>weight</key>
			<real>20</real>
		</dict>
		<key>^Resources/</key>
		<dict>
			<key>weight</key>
			<real>20</real>
		</dict>
		<key>^Resources/.*\.lproj/</key>
		<dict>
			<key>optional</key>
			<true/>
			<key>weight</key>
			<real>1000</real>
		</dict>
		<key>^Resources/.*\.lproj/locversion.plist$</key>
		<dict>
			<key>omit</key>
			<true/>
			<key>weight</key>
			<real>1100</real>
		</dict>
		<key>^Resources/Base\.lproj/</key>
		<dict>
			<key>weight</key>
			<real>1010</real>
		</dict>
		<key>^[^/]+$</key>
		<dict>
			<key>nested</key>
			<true/>
			<key>weight</key>
			<real>10</real>
		</dict>
		<key>^embedded\.provisionprofile$</key>
		<dict>
			<key>weight</key>
			<real>20</real>
		</dict>
		<key>^version\.plist$</key>
		<dict>
			<key>weight</key>
			<real>20</real>
		</dict>
	</dict>
`

// emptyRequirements is an empty requirement set, which ad-hoc signatures
// carry (codesign: "Internal requirements count=0 size=12").
var emptyRequirements = []byte{0xfa, 0xde, 0x0c, 0x01, 0, 0, 0, 12, 0, 0, 0, 0}

// SignBundle replaces the code signature of img, an x86-64 executable as
// Link wrote it, with an ad-hoc bundle signature: identifier id (the
// bundle id), Info.plist and CodeResources bound in through special slots,
// an empty requirement set and an empty CMS blob, as `codesign --sign -`
// writes for an app. The signature stays at the end of the file and the
// code it covers is unchanged, except for the load commands that give its
// size.
func SignBundle(img []byte, id string, infoPlist, codeResources []byte) ([]byte, error) {
	le := binary.LittleEndian
	if len(img) < 32 || le.Uint32(img) != mhMagic64 {
		return nil, fmt.Errorf("macho: not a 64-bit Mach-O image")
	}
	ncmds := int(le.Uint32(img[16:]))
	off := 32
	sigCmd, linkCmd := -1, -1
	var textSize int64
	for i := 0; i < ncmds; i++ {
		if off+8 > len(img) {
			return nil, fmt.Errorf("macho: truncated load commands")
		}
		cmd, size := le.Uint32(img[off:]), int(le.Uint32(img[off+4:]))
		switch cmd {
		case lcCodeSig:
			sigCmd = off
		case lcSegment64:
			name := string(bytes.TrimRight(img[off+8:off+24], "\x00"))
			switch name {
			case "__LINKEDIT":
				linkCmd = off
			case "__TEXT":
				textSize = int64(le.Uint64(img[off+48:])) // filesize
			}
		}
		off += size
	}
	if sigCmd < 0 || linkCmd < 0 {
		return nil, fmt.Errorf("macho: no code signature or __LINKEDIT to replace")
	}
	codeLimit := int64(le.Uint32(img[sigCmd+8:]))
	if codeLimit+int64(le.Uint32(img[sigCmd+12:])) != int64(len(img)) {
		return nil, fmt.Errorf("macho: the code signature is not at the end of the file")
	}
	special := [][]byte{infoPlist, emptyRequirements, codeResources} // slots 1, 2, 3
	size := bundleSignatureSize(codeLimit, id, len(special))

	out := append([]byte{}, img[:codeLimit]...)
	linkOff := int64(le.Uint64(out[linkCmd+40:]))
	linkSize := codeLimit + size - linkOff
	le.PutUint32(out[sigCmd+12:], uint32(size))
	le.PutUint64(out[linkCmd+32:], uint64(alignUp(linkSize, pageSize))) // vmsize
	le.PutUint64(out[linkCmd+48:], uint64(linkSize))                    // filesize

	sig := make([]byte, size)
	be := binary.BigEndian
	nblobs := 3
	cdOff := int64(superBlobSize + blobIndexSize*nblobs)
	cdSize := codeDirectorySize + int64(len(id)) + 1 + int64(len(special)+int((codeLimit+csPageSize-1)/csPageSize))*sha256.Size
	reqOff := cdOff + cdSize
	cmsOff := reqOff + int64(len(emptyRequirements))
	be.PutUint32(sig[0:], csMagicEmbedded)
	be.PutUint32(sig[4:], uint32(size))
	be.PutUint32(sig[8:], uint32(nblobs))
	for i, e := range [][2]int64{{csSlotCodeDir, cdOff}, {csSlotRequirements, reqOff}, {csSlotSignature, cmsOff}} {
		be.PutUint32(sig[superBlobSize+blobIndexSize*i:], uint32(e[0]))
		be.PutUint32(sig[superBlobSize+blobIndexSize*i+4:], uint32(e[1]))
	}
	copy(sig[reqOff:], emptyRequirements)
	be.PutUint32(sig[cmsOff:], csMagicBlobWrapper) // no CMS signature: ad hoc
	be.PutUint32(sig[cmsOff+4:], 8)

	cd := sig[cdOff : cdOff+cdSize]
	nhash := (codeLimit + csPageSize - 1) / csPageSize
	identOff := uint32(codeDirectorySize)
	hashOff := identOff + uint32(len(id)) + 1 + uint32(len(special))*sha256.Size
	be.PutUint32(cd[0:], csMagicCodeDir)
	be.PutUint32(cd[4:], uint32(cdSize))
	be.PutUint32(cd[8:], csVersion)
	be.PutUint32(cd[12:], csAdhoc)
	be.PutUint32(cd[16:], hashOff)
	be.PutUint32(cd[20:], identOff)
	be.PutUint32(cd[24:], uint32(len(special)))
	be.PutUint32(cd[28:], uint32(nhash))
	be.PutUint32(cd[32:], uint32(codeLimit))
	cd[36] = sha256.Size
	cd[37] = csHashSHA256
	cd[39] = csPageBits
	be.PutUint64(cd[72:], uint64(textSize)) // exec segment: __TEXT, at offset 0
	be.PutUint64(cd[80:], csExecSegMainBin)
	copy(cd[identOff:], id)
	for i, d := range special { // slot n's hash sits n hashes before the code hashes
		sum := sha256.Sum256(d)
		copy(cd[int(hashOff)-(i+1)*sha256.Size:], sum[:])
	}
	for i := int64(0); i < nhash; i++ {
		end := (i + 1) * csPageSize
		if end > codeLimit {
			end = codeLimit
		}
		sum := sha256.Sum256(out[i*csPageSize : end])
		copy(cd[int64(hashOff)+i*sha256.Size:], sum[:])
	}
	return append(out, sig...), nil
}

func bundleSignatureSize(codeLimit int64, id string, nspecial int) int64 {
	nhash := (codeLimit + csPageSize - 1) / csPageSize
	return superBlobSize + 3*blobIndexSize +
		codeDirectorySize + int64(len(id)) + 1 + (int64(nspecial)+nhash)*sha256.Size +
		int64(len(emptyRequirements)) + 8
}
