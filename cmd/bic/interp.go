package main

import (
	"fmt"
	"math"
	"os"
	"strconv"
	"strings"

	"git.philab.io/ryan/bismuth/compiler/ir"
)

// runInterp executes main in the IR interpreter (no native code needed).
// It is a development aid; the interpreter supports a libc subset.
func runInterp(m *ir.Module) int {
	it := ir.NewInterpreter(m)
	it.MaxSteps = 2_000_000_000
	zero := func(it *ir.Interpreter, a []uint64, _ []ir.Type) (uint64, error) { return 0, nil }
	it.Externs = map[string]ir.Extern{
		"isatty":                zero,
		"pthread_mutex_lock":    zero,
		"pthread_mutex_unlock":  zero,
		"pthread_mutex_init":    zero,
		"pthread_mutex_destroy": zero,
		"getenv":                zero,
		"__errno_location": func(it *ir.Interpreter, a []uint64, _ []ir.Type) (uint64, error) {
			return it.Alloc(8), nil
		},
		"snprintf": func(it *ir.Interpreter, a []uint64, ts []ir.Type) (uint64, error) {
			f, err := it.CString(a[2])
			if err != nil {
				return 0, err
			}
			out := cfmt(f, a[3:])
			if int64(len(out)) >= int64(a[1]) {
				out = out[:a[1]-1]
			}
			if err := it.Write(a[0], append([]byte(out), 0)); err != nil {
				return 0, err
			}
			return uint64(len(out)), nil
		},
		"strtod": func(it *ir.Interpreter, a []uint64, _ []ir.Type) (uint64, error) {
			s, err := it.CString(a[0])
			if err != nil {
				return 0, err
			}
			n := len(s)
			v, perr := strconv.ParseFloat(strings.TrimSpace(s), 64)
			if perr != nil {
				n = 0
			}
			if a[1] != 0 {
				it.WriteInt(a[1], 8, a[0]+uint64(n))
			}
			return math.Float64bits(v), nil
		},
	}
	f32fn := func(fn func(float64) float64) ir.Extern {
		return func(it *ir.Interpreter, a []uint64, _ []ir.Type) (uint64, error) {
			x := float64(math.Float32frombits(uint32(a[0])))
			return uint64(math.Float32bits(float32(fn(x)))), nil
		}
	}
	for name, fn := range map[string]func(float64) float64{"sinf": math.Sin, "cosf": math.Cos, "tanf": math.Tan,
		"floorf": math.Floor, "ceilf": math.Ceil, "roundf": math.Round, "asin": math.Asin, "acos": math.Acos, "atan": math.Atan,
		"log2": math.Log2, "log10": math.Log10} {
		if name[len(name)-1] == 'f' {
			it.Externs[name] = f32fn(fn)
		} else {
			fn := fn
			it.Externs[name] = func(it *ir.Interpreter, a []uint64, _ []ir.Type) (uint64, error) {
				return math.Float64bits(fn(math.Float64frombits(a[0]))), nil
			}
		}
	}
	it.Externs["powf"] = func(it *ir.Interpreter, a []uint64, _ []ir.Type) (uint64, error) {
		x := float64(math.Float32frombits(uint32(a[0])))
		y := float64(math.Float32frombits(uint32(a[1])))
		return uint64(math.Float32bits(float32(math.Pow(x, y)))), nil
	}
	ret, und, err := it.Call("main", 0, 0)
	os.Stdout.Write(it.Stdout.Bytes())
	os.Stderr.Write(it.Stderr.Bytes())
	if err != nil {
		fmt.Fprintf(os.Stderr, "interp: %v\n", err)
		return 1
	}
	_ = und
	return int(int32(ret))
}

// cfmt implements the few printf conversions std uses: %.*g %.*f %.*e.
func cfmt(f string, args []uint64) string {
	var b strings.Builder
	ai := 0
	for i := 0; i < len(f); i++ {
		if f[i] != '%' {
			b.WriteByte(f[i])
			continue
		}
		i++
		prec := -1
		if strings.HasPrefix(f[i:], ".*") {
			prec = int(int32(args[ai]))
			ai++
			i += 2
		}
		c := f[i]
		v := math.Float64frombits(args[ai])
		ai++
		switch c {
		case 'g':
			b.WriteString(cG(v, prec))
		case 'f':
			b.WriteString(strconv.FormatFloat(v, 'f', prec, 64))
		case 'e':
			s := strconv.FormatFloat(v, 'e', prec, 64)
			b.WriteString(s)
		}
	}
	return b.String()
}

func cG(v float64, prec int) string {
	if prec == 0 {
		prec = 1
	}
	if prec < 0 {
		prec = 6
	}
	exp := 0
	if v != 0 {
		exp = int(math.Floor(math.Log10(math.Abs(v))))
		// correct rounding effects
		s := strconv.FormatFloat(v, 'e', prec-1, 64)
		if k := strings.IndexByte(s, 'e'); k > 0 {
			exp, _ = strconv.Atoi(s[k+1:])
		}
	}
	if exp < -4 || exp >= prec {
		s := strconv.FormatFloat(v, 'e', prec-1, 64)
		mant, ex, _ := strings.Cut(s, "e")
		if strings.Contains(mant, ".") {
			mant = strings.TrimRight(strings.TrimRight(mant, "0"), ".")
		}
		e, _ := strconv.Atoi(ex)
		sign := "+"
		if e < 0 {
			sign = "-"
			e = -e
		}
		return fmt.Sprintf("%se%s%02d", mant, sign, e)
	}
	s := strconv.FormatFloat(v, 'f', prec-1-exp, 64)
	if strings.Contains(s, ".") {
		s = strings.TrimRight(strings.TrimRight(s, "0"), ".")
	}
	return s
}
