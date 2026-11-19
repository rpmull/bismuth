// Package icon turns a program's icon, given as a PNG or a .ico file, into
// the forms the platforms want: a .ico (for the Windows resources that
// package pe writes) and a .icns (for a macOS .app bundle).
//
// Missing sizes are made by shrinking the largest image with a box filter
// (each output pixel is the area-weighted average of the source pixels it
// covers, in premultiplied alpha). Images are never enlarged: a source of
// 1024x1024 gives every size, a smaller one only the sizes up to its own.
// A source that isn't square is centred on a transparent square first.
package icon

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"image"
	"image/color"
	"image/draw"
	"image/png"
	"math"
)

// Icon is a decoded icon.
type Icon struct {
	img image.Image // the largest image, square
	ico []byte      // the .ico file it came from, if it did
}

// Decode reads a PNG or .ico file.
func Decode(data []byte) (*Icon, error) {
	if bytes.HasPrefix(data, pngMagic) {
		img, err := png.Decode(bytes.NewReader(data))
		if err != nil {
			return nil, fmt.Errorf("icon: %v", err)
		}
		return fromImage(img, nil)
	}
	le := binary.LittleEndian
	if len(data) >= 6 && le.Uint16(data) == 0 && le.Uint16(data[2:]) == 1 {
		return decodeICO(data)
	}
	return nil, fmt.Errorf("icon: not a PNG or .ico file")
}

var pngMagic = []byte("\x89PNG\r\n\x1a\n")

func fromImage(img image.Image, ico []byte) (*Icon, error) {
	b := img.Bounds()
	w, h := b.Dx(), b.Dy()
	if w < 16 || h < 16 {
		return nil, fmt.Errorf("icon: %dx%d is too small (16x16 at least; 1024x1024 gives every size)", w, h)
	}
	n := w
	if h > n {
		n = h
	}
	sq := image.NewRGBA(image.Rect(0, 0, n, n))
	draw.Draw(sq, image.Rect((n-w)/2, (n-h)/2, (n-w)/2+w, (n-h)/2+h), img, b.Min, draw.Src)
	return &Icon{img: sq, ico: ico}, nil
}

// decodeICO keeps the file for Windows and decodes its largest image that
// is a PNG or a 32-bit DIB.
func decodeICO(data []byte) (*Icon, error) {
	le := binary.LittleEndian
	n := int(le.Uint16(data[4:]))
	if n == 0 || len(data) < 6+16*n {
		return nil, fmt.Errorf("icon: truncated .ico file")
	}
	var best image.Image
	for i := 0; i < n; i++ {
		e := data[6+16*i:]
		size, off := le.Uint32(e[8:]), le.Uint32(e[12:])
		if size == 0 || uint64(off)+uint64(size) > uint64(len(data)) {
			return nil, fmt.Errorf("icon: .ico image %d lies outside the file", i)
		}
		img, err := decodeEntry(data[off : off+size])
		if err != nil || img == nil {
			continue
		}
		if best == nil || img.Bounds().Dx() > best.Bounds().Dx() {
			best = img
		}
	}
	if best == nil {
		return nil, fmt.Errorf("icon: no PNG or 32-bit image in the .ico file")
	}
	return fromImage(best, data)
}

func decodeEntry(d []byte) (image.Image, error) {
	if bytes.HasPrefix(d, pngMagic) {
		return png.Decode(bytes.NewReader(d))
	}
	le := binary.LittleEndian
	if len(d) < 40 || le.Uint32(d) != 40 || le.Uint16(d[14:]) != 32 || le.Uint32(d[16:]) != 0 {
		return nil, nil // palette and 24-bit images: not worth decoding
	}
	w, h := int(int32(le.Uint32(d[4:]))), int(int32(le.Uint32(d[8:])))/2
	if w <= 0 || h <= 0 || w > 256 || h > 256 || len(d) < 40+4*w*h {
		return nil, fmt.Errorf("bad DIB")
	}
	img := image.NewNRGBA(image.Rect(0, 0, w, h))
	for y := 0; y < h; y++ {
		row := d[40+4*w*(h-1-y):] // bottom-up
		for x := 0; x < w; x++ {
			p := row[4*x:]
			img.SetNRGBA(x, y, color.NRGBA{p[2], p[1], p[0], p[3]})
		}
	}
	return img, nil
}

// Size is the side of the largest image, in pixels.
func (ic *Icon) Size() int { return ic.img.Bounds().Dx() }

// Resize shrinks the icon to n x n pixels (or returns it at its own size).
func (ic *Icon) Resize(n int) *image.RGBA {
	return boxResize(ic.img.(*image.RGBA), n)
}

// PNG is the icon at n x n pixels as a PNG file.
func (ic *Icon) PNG(n int) []byte {
	var b bytes.Buffer
	enc := png.Encoder{CompressionLevel: png.BestCompression}
	enc.Encode(&b, ic.Resize(n))
	return b.Bytes()
}

// icoSizes are the sizes of a Windows icon: small icons at 100%, 125%,
// 150% and 200% scaling (16, 20, 24, 32), large ones (32, 40, 48, 64) and
// the 256 that Explorer's large views use.
var icoSizes = []int{16, 20, 24, 32, 40, 48, 64, 256}

// ICO returns a .ico file: the original if the icon came from one, else
// one with every size up to the source's, 32-bit DIBs below 256 pixels
// (which every Windows tool reads) and a PNG at 256.
func (ic *Icon) ICO() []byte {
	if ic.ico != nil {
		return ic.ico
	}
	var imgs [][]byte
	var sizes []int
	for _, n := range icoSizes {
		if n > ic.Size() {
			break
		}
		sizes = append(sizes, n)
		if n == 256 {
			imgs = append(imgs, ic.PNG(n))
		} else {
			imgs = append(imgs, dib(ic.Resize(n)))
		}
	}
	var b bytes.Buffer
	le := binary.LittleEndian
	binary.Write(&b, le, [3]uint16{0, 1, uint16(len(imgs))})
	off := 6 + 16*len(imgs)
	for i, d := range imgs {
		n := byte(sizes[i]) // 256 is written as 0
		b.Write([]byte{n, n, 0, 0})
		binary.Write(&b, le, [2]uint16{1, 32})
		binary.Write(&b, le, [2]uint32{uint32(len(d)), uint32(off)})
		off += len(d)
	}
	for _, d := range imgs {
		b.Write(d)
	}
	return b.Bytes()
}

// dib is an icon image as a 32-bit BGRA bitmap: the BITMAPINFOHEADER (with
// the height doubled for the mask), the rows bottom-up, then the 1-bit AND
// mask, all zero since alpha does its job.
func dib(img *image.RGBA) []byte {
	n := img.Bounds().Dx()
	var b bytes.Buffer
	le := binary.LittleEndian
	maskRow := (n + 31) / 32 * 4
	binary.Write(&b, le, struct {
		Size, W, H       uint32
		Planes, Bits     uint16
		Compression, Img uint32
		XPPM, YPPM, Clr  uint32
		ClrImportant     uint32
	}{40, uint32(n), uint32(2 * n), 1, 32, 0, uint32(4*n*n + maskRow*n), 0, 0, 0, 0})
	for y := n - 1; y >= 0; y-- {
		for x := 0; x < n; x++ {
			c := color.NRGBAModel.Convert(img.RGBAAt(x, y)).(color.NRGBA)
			b.Write([]byte{c.B, c.G, c.R, c.A})
		}
	}
	b.Write(make([]byte, maskRow*n))
	return b.Bytes()
}

// icnsTypes are the PNG entries of a .icns file, with their sizes in
// pixels: 16, 32, 128, 256 and 512 points at 1x and 2x.
var icnsTypes = []struct {
	typ  string
	size int
}{
	{"icp4", 16}, {"ic11", 32}, // 16 pt
	{"icp5", 32}, {"ic12", 64}, // 32 pt
	{"ic07", 128}, {"ic13", 256}, // 128 pt
	{"ic08", 256}, {"ic14", 512}, // 256 pt
	{"ic09", 512}, {"ic10", 1024}, // 512 pt
}

// ICNS returns a macOS .icns file: the 'icns' header, then one PNG entry
// per size up to the source's (macOS 10.7 and later read PNG entries of
// these types).
func (ic *Icon) ICNS() []byte {
	var body bytes.Buffer
	pngs := map[int][]byte{}
	for _, t := range icnsTypes {
		if t.size > ic.Size() {
			continue
		}
		p, ok := pngs[t.size]
		if !ok {
			p = ic.PNG(t.size)
			pngs[t.size] = p
		}
		body.WriteString(t.typ)
		binary.Write(&body, binary.BigEndian, uint32(8+len(p)))
		body.Write(p)
	}
	var b bytes.Buffer
	b.WriteString("icns")
	binary.Write(&b, binary.BigEndian, uint32(8+body.Len()))
	b.Write(body.Bytes())
	return b.Bytes()
}

// boxResize shrinks a square premultiplied image to n x n by area
// averaging; it returns src itself when n is its size.
func boxResize(src *image.RGBA, n int) *image.RGBA {
	s := src.Bounds().Dx()
	if n >= s {
		return src
	}
	w := boxWeights(s, n)
	// rows first (s x n), then columns (n x n), in float64
	tmp := make([]float64, 4*s*n)
	for y := 0; y < s; y++ {
		row := src.Pix[y*src.Stride:]
		for x := 0; x < n; x++ {
			var acc [4]float64
			for _, c := range w[x] {
				p := row[4*c.i:]
				for k := 0; k < 4; k++ {
					acc[k] += float64(c.w * float64(p[k])) // no fused multiply-add: the same bytes on every host
				}
			}
			copy(tmp[4*(y*n+x):], acc[:])
		}
	}
	dst := image.NewRGBA(image.Rect(0, 0, n, n))
	for y := 0; y < n; y++ {
		for x := 0; x < n; x++ {
			var acc [4]float64
			for _, c := range w[y] {
				p := tmp[4*(c.i*n+x):]
				for k := 0; k < 4; k++ {
					acc[k] += float64(c.w * p[k])
				}
			}
			for k := 0; k < 4; k++ {
				dst.Pix[y*dst.Stride+4*x+k] = uint8(math.Min(255, math.Round(acc[k])))
			}
		}
	}
	return dst
}

type weight struct {
	i int
	w float64
}

// boxWeights gives, for each of n output pixels along an axis of s source
// pixels, the source pixels it covers and their shares (summing to 1).
func boxWeights(s, n int) [][]weight {
	out := make([][]weight, n)
	scale := float64(s) / float64(n)
	for x := 0; x < n; x++ {
		lo, hi := float64(x)*scale, float64(x+1)*scale
		for i := int(lo); i < s && float64(i) < hi; i++ {
			a, b := math.Max(lo, float64(i)), math.Min(hi, float64(i+1))
			if b > a {
				out[x] = append(out[x], weight{i, (b - a) / scale})
			}
		}
	}
	return out
}
