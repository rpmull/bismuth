//go:build ignore

// appicon draws bismuth-app.png, the Bismuth application icon: the
// stepped hopper crystal of bismuth.svg on a dark rounded square that fits
// macOS's icon grid (824 of 1024 pixels). Regenerate with
//
//	go run install/assets/appicon.go
//
// It is the icon CI builds examples/window with (bic build --icon), and a
// stand-in for programs that have none of their own.
package main

import (
	"image"
	"image/color"
	"image/png"
	"math"
	"os"
)

const (
	size = 1024
	ss   = 4 // samples per pixel side
)

// gradient is bismuth.svg's: pink, blue, gold along the diagonal.
var stops = []struct {
	t       float64
	r, g, b float64
}{{0, 0xe0, 0x5f, 0xb0}, {0.5, 0x5b, 0x7c, 0xf0}, {1, 0xe8, 0xb2, 0x3a}}

func grad(t float64) (float64, float64, float64) {
	t = math.Max(0, math.Min(1, t))
	for i := 1; i < len(stops); i++ {
		if t <= stops[i].t {
			a, b := stops[i-1], stops[i]
			u := (t - a.t) / (b.t - a.t)
			return a.r + (b.r-a.r)*u, a.g + (b.g-a.g)*u, a.b + (b.b-a.b)*u
		}
	}
	s := stops[len(stops)-1]
	return s.r, s.g, s.b
}

// inRoundRect reports whether (x, y) is inside the square [lo, hi]² with
// corners of radius r.
func inRoundRect(x, y, lo, hi, r float64) bool {
	if x < lo || x > hi || y < lo || y > hi {
		return false
	}
	cx := math.Max(lo+r, math.Min(hi-r, x))
	cy := math.Max(lo+r, math.Min(hi-r, y))
	return (x-cx)*(x-cx)+(y-cy)*(y-cy) <= r*r
}

func in(x, y, lo, hi float64) bool { return x >= lo && x < hi && y >= lo && y < hi }

// sample is the colour at a point: the crystal (an outer square frame
// and an inner square, as in bismuth.svg's 28/18/10 unit squares) over the
// background, or nothing outside the rounded square.
func sample(x, y float64) (r, g, b, a float64) {
	if !inRoundRect(x, y, 100, 924, 185) {
		return 0, 0, 0, 0
	}
	const c, u = 512.0, 20.0 // centre, pixels per svg unit
	crystal := in(x, y, c-14*u, c+14*u) && !in(x, y, c-9*u, c+9*u) || in(x, y, c-5*u, c+5*u)
	if crystal {
		r, g, b = grad((x + y - 2*(c-14*u)) / (4 * 14 * u))
		return r, g, b, 255
	}
	t := y / size // background: dark violet, lighter at the top
	return 0x2e - 0x12*t, 0x29 - 0x10*t, 0x45 - 0x18*t, 255
}

func main() {
	img := image.NewNRGBA(image.Rect(0, 0, size, size))
	for py := 0; py < size; py++ {
		for px := 0; px < size; px++ {
			var r, g, b, a float64
			for sy := 0; sy < ss; sy++ {
				for sx := 0; sx < ss; sx++ {
					cr, cg, cb, ca := sample(float64(px)+(float64(sx)+0.5)/ss, float64(py)+(float64(sy)+0.5)/ss)
					r += cr * ca
					g += cg * ca
					b += cb * ca
					a += ca
				}
			}
			if a == 0 {
				continue
			}
			img.SetNRGBA(px, py, color.NRGBA{uint8(math.Round(r / a)), uint8(math.Round(g / a)), uint8(math.Round(b / a)), uint8(math.Round(a / (ss * ss)))})
		}
	}
	f, err := os.Create("install/assets/bismuth-app.png")
	if err != nil {
		panic(err)
	}
	defer f.Close()
	if err := (&png.Encoder{CompressionLevel: png.BestCompression}).Encode(f, img); err != nil {
		panic(err)
	}
}
