package icon

import (
	"bytes"
	"encoding/binary"
	"image"
	"image/color"
	"image/png"
	"os"
	"testing"
)

func pngOf(img image.Image) []byte {
	var b bytes.Buffer
	png.Encode(&b, img)
	return b.Bytes()
}

// checker is an n x n image of 2x2 blocks of opaque red and transparent.
func checker(n int) image.Image {
	img := image.NewNRGBA(image.Rect(0, 0, n, n))
	for y := 0; y < n; y++ {
		for x := 0; x < n; x++ {
			if (x/2+y/2)%2 == 0 {
				img.SetNRGBA(x, y, color.NRGBA{255, 0, 0, 255})
			}
		}
	}
	return img
}

func TestBoxResize(t *testing.T) {
	ic, err := Decode(pngOf(checker(64)))
	if err != nil {
		t.Fatal(err)
	}
	// 4x4 blocks average to half-transparent red, premultiplied 128/255
	small := ic.Resize(16)
	for _, p := range [][2]int{{0, 0}, {7, 9}, {15, 15}} {
		c := small.RGBAAt(p[0], p[1])
		if c.R != 128 || c.G != 0 || c.A != 128 {
			t.Errorf("pixel %v = %v", p, c)
		}
	}
	// a non-integer ratio keeps the weights summing to 1: a uniform image
	// stays uniform
	solid := image.NewNRGBA(image.Rect(0, 0, 100, 100))
	for i := range solid.Pix {
		solid.Pix[i] = []byte{10, 200, 30, 255}[i%4]
	}
	ic, err = Decode(pngOf(solid))
	if err != nil {
		t.Fatal(err)
	}
	r := ic.Resize(48)
	for y := 0; y < 48; y++ {
		for x := 0; x < 48; x++ {
			if c := r.RGBAAt(x, y); c != (color.RGBA{10, 200, 30, 255}) {
				t.Fatalf("(%d,%d) = %v", x, y, c)
			}
		}
	}
	if ic.Resize(100) != ic.img || ic.Resize(200) != ic.img {
		t.Error("resizing to the source's size or larger should return it")
	}
}

func TestNotSquare(t *testing.T) {
	ic, err := Decode(pngOf(image.NewNRGBA(image.Rect(0, 0, 40, 20))))
	if err != nil {
		t.Fatal(err)
	}
	if ic.Size() != 40 {
		t.Errorf("size %d, want 40", ic.Size())
	}
	if _, err := Decode(pngOf(image.NewNRGBA(image.Rect(0, 0, 8, 8)))); err == nil {
		t.Error("an 8x8 icon was accepted")
	}
	if _, err := Decode([]byte("GIF89a")); err == nil {
		t.Error("a GIF was accepted")
	}
}

func TestICOFromPNG(t *testing.T) {
	src, err := os.ReadFile("../../install/assets/bismuth-app.png")
	if err != nil {
		t.Fatal(err)
	}
	ic, err := Decode(src)
	if err != nil {
		t.Fatal(err)
	}
	if ic.Size() != 1024 {
		t.Fatalf("bismuth-app.png is %d pixels, want 1024", ic.Size())
	}
	ico := ic.ICO()
	le := binary.LittleEndian
	n := int(le.Uint16(ico[4:]))
	if le.Uint16(ico) != 0 || le.Uint16(ico[2:]) != 1 || n != len(icoSizes) {
		t.Fatalf("header % x", ico[:6])
	}
	for i := 0; i < n; i++ {
		e := ico[6+16*i:]
		w := int(e[0])
		if w == 0 {
			w = 256
		}
		size, off := le.Uint32(e[8:]), le.Uint32(e[12:])
		d := ico[off : off+size]
		if w != icoSizes[i] || int(e[1]) != int(e[0]) || le.Uint16(e[6:]) != 32 {
			t.Errorf("entry %d: % x", i, e[:16])
		}
		if w == 256 {
			img, err := png.Decode(bytes.NewReader(d))
			if err != nil || img.Bounds().Dx() != 256 {
				t.Errorf("256 entry: %v", err)
			}
			continue
		}
		// a DIB: header, w*w BGRA, mask rows of whole 32-bit words
		mask := (w + 31) / 32 * 4 * w
		if le.Uint32(d) != 40 || int(le.Uint32(d[4:])) != w || int(le.Uint32(d[8:])) != 2*w ||
			le.Uint16(d[14:]) != 32 || len(d) != 40+4*w*w+mask {
			t.Errorf("%dx%d DIB header % x, %d bytes", w, w, d[:16], len(d))
		}
		// read back through decodeEntry: the centre is the crystal (opaque),
		// the corner outside the rounded square is transparent
		img, err := decodeEntry(d)
		if err != nil {
			t.Fatal(err)
		}
		if a := color.NRGBAModel.Convert(img.At(0, 0)).(color.NRGBA).A; a != 0 {
			t.Errorf("%d: corner alpha %d", w, a)
		}
		if a := color.NRGBAModel.Convert(img.At(w/2, w/2)).(color.NRGBA).A; a != 255 {
			t.Errorf("%d: centre alpha %d", w, a)
		}
	}
	// a small source gives only the sizes up to its own
	ic, _ = Decode(pngOf(checker(32)))
	if n := le.Uint16(ic.ICO()[4:]); n != 4 { // 16, 20, 24, 32
		t.Errorf("%d images from a 32x32 source", n)
	}
}

func TestICOSource(t *testing.T) {
	data, err := os.ReadFile("../../install/assets/bismuth.ico")
	if err != nil {
		t.Fatal(err)
	}
	ic, err := Decode(data)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(ic.ICO(), data) {
		t.Error("a .ico source should be used as it is")
	}
	if ic.Size() != 256 {
		t.Errorf("largest image %d, want the 256 PNG", ic.Size())
	}
}

func TestICNS(t *testing.T) {
	src, err := os.ReadFile("../../install/assets/bismuth-app.png")
	if err != nil {
		t.Fatal(err)
	}
	ic, err := Decode(src)
	if err != nil {
		t.Fatal(err)
	}
	icns := ic.ICNS()
	be := binary.BigEndian
	if string(icns[:4]) != "icns" || int(be.Uint32(icns[4:])) != len(icns) {
		t.Fatalf("header % x, %d bytes", icns[:8], len(icns))
	}
	var types []string
	for p := 8; p < len(icns); {
		typ, n := string(icns[p:p+4]), int(be.Uint32(icns[p+4:]))
		if n < 8 || p+n > len(icns) {
			t.Fatalf("%s: length %d at %d", typ, n, p)
		}
		img, err := png.Decode(bytes.NewReader(icns[p+8 : p+n]))
		if err != nil {
			t.Fatalf("%s: %v", typ, err)
		}
		want := 0
		for _, e := range icnsTypes {
			if e.typ == typ {
				want = e.size
			}
		}
		if img.Bounds().Dx() != want || img.Bounds().Dy() != want {
			t.Errorf("%s is %v, want %d pixels", typ, img.Bounds(), want)
		}
		types = append(types, typ)
		p += n
	}
	if len(types) != len(icnsTypes) {
		t.Errorf("entries %v", types)
	}
	// from 256 pixels: nothing larger
	ic, _ = Decode(pngOf(checker(256)))
	if n := bytes.Count(ic.ICNS(), []byte("IHDR")); n != 7 { // 16..256 at 1x, 16..128 at 2x
		t.Errorf("%d PNGs from a 256 source", n)
	}
}
