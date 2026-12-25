#!/usr/bin/env python3
"""Writes std/core/math_uefi.bi, the C math functions of the osmx and uefi
targets, from musl's source.

    genlibm.py MUSL BIC [WORK]

MUSL is musl 1.2.5's source folder, BIC a bic with c2bi, WORK a folder for
the files between (./libm-work). It needs cc. The steps: join musl's files
into one C file (WORK/libm.c), translate it with bic c2bi, read the tables
out of a C program, and write the Bismuth file with std's names. check.c
compares the results, bit for bit, with musl's (see its first lines).
"""
import os
import re
import subprocess
import sys

DATA = 'exp_data log_data pow_data log2_data exp2f_data logf_data log2f_data powf_data'.split()
FILES = '''__math_xflow __math_uflow __math_oflow __math_divzero __math_invalid
__math_xflowf __math_uflowf __math_oflowf __math_divzerof __math_invalidf
trunc floor ceil round truncf floorf ceilf roundf scalbn fmod fmodf
exp exp2 expm1 log log2 log10 log1p pow
__rem_pio2_large __rem_pio2 __sin __cos __tan sin cos tan
asin acos atan atan2 __expo2 sinh cosh tanh asinh acosh atanh cbrt hypot
expf exp2f logf log2f powf __rem_pio2f __sindf __cosdf __tandf sinf cosf tanf hypotf'''.split()
INTERNAL = {'scalbn'}

HEAD = '''#include <stdint.h>
typedef double double_t; typedef float float_t;
#define hidden
#define WANT_ROUNDING 1
#define TOINT_INTRINSICS 0
#define issignalingf_inline(x) 0
#define issignaling_inline(x) 0
#define predict_true(x) (x)
#define predict_false(x) (x)
#define INFINITY m_inf()
#define NAN m_nan()
#define FLT_EVAL_METHOD 0
#define DBL_EPSILON 2.22044604925031308085e-16
#define FLT_EPSILON 1.1920928955078125e-07F
#define M_PI_2 1.57079632679489661923
#define isnan(x) ((x) != (x))
#define eval_as_float(x) (x)
#define eval_as_double(x) (x)
#define fp_barrier(x) (x)
#define fp_barrierf(x) (x)
#define fp_force_eval(x) ((void)0)
#define fp_force_evalf(x) ((void)0)
#define FORCE_EVAL(x) ((void)0)
#define asuint(x) m_bits32(x)
#define asfloat(x) m_float32(x)
#define asuint64(x) m_bits64(x)
#define asdouble(x) m_float64(x)
#define fabs(x) m_abs64(x)
#define fabsf(x) m_abs32(x)
#define sqrt(x) m_sqrt64(x)
#define sqrtf(x) m_sqrt32(x)
double m_inf(void); double m_nan(void);
uint32_t m_bits32(float); float m_float32(uint32_t);
uint64_t m_bits64(double); double m_float64(uint64_t);
double m_abs64(double); float m_abs32(float);
double m_sqrt64(double); float m_sqrt32(float);
'''

# what the C names of HEAD are in C (for the table reader and check.c) ...
SHIM = '''#include <stdint.h>
#include <string.h>
double m_inf(void) { return __builtin_inf(); } double m_nan(void) { return __builtin_nan(""); }
uint32_t m_bits32(float f) { uint32_t u; memcpy(&u, &f, 4); return u; }
float m_float32(uint32_t u) { float f; memcpy(&f, &u, 4); return f; }
uint64_t m_bits64(double f) { uint64_t u; memcpy(&u, &f, 8); return u; }
double m_float64(uint64_t u) { double f; memcpy(&f, &u, 8); return f; }
double m_abs64(double x) { return __builtin_fabs(x); } float m_abs32(float x) { return __builtin_fabsf(x); }
double sqrt(double); float sqrtf(float);
double m_sqrt64(double x) { return sqrt(x); } float m_sqrt32(float x) { return sqrtf(x); }
'''

# ... and in Bismuth
PRELUDE = '''fn efiBits64(f64 x) : u64 { core.bitcast<u64>(x) }
fn efiFloat64(u64 x) : f64 { core.bitcast<f64>(x) }
fn efiBits32(f32 x) : u32 { core.bitcast<u32>(x) }
fn efiFloat32(u32 x) : f32 { core.bitcast<f32>(x) }
fn efiInf() : f64 { core.bitcast<f64>(0x7ff0000000000000u64) }
fn efiNan() : f64 { core.bitcast<f64>(0x7ff8000000000000u64) }
fn efiAbs64(f64 x) : f64 { core.bitcast<f64>(core.bitcast<u64>(x) & 0x7fffffffffffffffu64) }
fn efiAbs32(f32 x) : f32 { core.bitcast<f32>(core.bitcast<u32>(x) & 0x7fffffffu32) }
fn efiSqrt64(f64 x) : f64 { x.sqrt() }
fn efiSqrt32(f32 x) : f32 { x.sqrt() }
'''


def commas(s):
    """s split at the commas outside brackets"""
    out, depth, cur = [], 0, ''
    for c in s:
        if c in '([{':
            depth += 1
        if c in ')]}':
            depth -= 1
        if c == ',' and depth == 0:
            out.append(cur)
            cur = ''
        else:
            cur += c
    return out + [cur]


def nocomments(s):
    s = re.sub(r'(?s)/\*.*?\*/', ' ', s)
    return re.sub(r'//[^\n]*', '', s)


def constants(s, prefix, tables):
    """musl's scalar constants as macros, its tables under names of their own"""
    names = set()

    def one(m):
        ty, out = m.group(1), []
        for d in commas(m.group(2)):
            name, val = (x.strip() for x in d.split('=', 1))
            t = re.match(r'(\w+)\s*\[(.*)\]$', name)
            if t:
                full = '%s_%s' % (prefix, t.group(1))
                tables.append(full)
                out.append('static const %s %s[%s] = %s;' % (ty, full, t.group(2), val))
                out.append('#define %s %s' % (t.group(1), full))
                names.add(t.group(1))
            else:
                out.append('#define %s ((%s)(%s))' % (name, ty, ' '.join(val.split())))
                names.add(name)
        return '\n'.join(out)

    s = re.sub(r'(?ms)^static const\s+(double_t|float_t|double|float|uint32_t|int32_t|int)\s(.*?);', one, s)
    return s, names


def unions(s):
    """union {double f; uint64_t i;} u: the integer alone, with casts"""
    def func(body):
        m = re.search(r'union \{(double|float) f; uint(64|32)_t i;\} ([^;]*);', body)
        if not m:
            return body
        w, decl, names = m.group(2), [], []
        for d in commas(m.group(3)):
            d = d.strip()
            n = re.match(r'\w+', d).group(0)
            v = re.search(r'\{(?:\.f = )?(\w+)\}', d)
            names.append(n)
            decl.append(n + (' = m_bits%s(%s)' % (w, v.group(1)) if v else ''))
        body = body[:m.start()] + 'uint%s_t %s;' % (w, ', '.join(decl)) + body[m.end():]
        for n in names:
            body = re.sub(r'\b%s\.i\b' % n, n, body)
            body = re.sub(r'\b%s\.f = ([^;]+);' % n, r'%s = m_bits%s(\1);' % (n, w), body)
            body = re.sub(r'\b%s\.f\b' % n, 'm_float%s(%s)' % (w, n), body)
        return body
    return re.sub(r'(?ms)^\{\n.*?^\}', lambda m: func(m.group(0)), s)


def join(musl):
    """(the one C file, its tables)"""
    math = musl + '/src/math/'
    h = open(musl + '/src/internal/libm.h').read()
    h = h[h.index('#define EXTRACT_WORDS'):h.index('hidden int ')]
    out, protos, body, tables = [HEAD, h], [], [], []

    def read(f):
        return re.sub(r'(?m)^#include.*\n|^weak_alias.*\n', '', nocomments(open(math + f).read()))

    for d in DATA:
        out.append(read(d + '.h'))
    for f in FILES + DATA:
        s, prefix = read(f + '.c'), f.strip('_')
        macros = set(re.findall(r'(?m)^#\s*define\s+(\w+)', s))
        if f in DATA:
            tables += re.findall(r'(?m)^const struct \w+ (\w+) =', s)
        else:
            s, names = constants(unions(s), prefix, tables)
            macros |= names
        own = set(re.findall(r'(?m)^static (?:inline )?\w+ (\w+)\(', s))
        body += ['#define %s %s_%s' % (n, prefix, n) for n in sorted(own)]
        body.append(s)
        body += ['#undef ' + n for n in sorted((own | macros) - set(re.findall(r'#define (\w+)', HEAD)))]
        protos += re.findall(r'(?m)^((?:hidden )?(?:double|float|int) \w+\([^;{]*\))\s*\{', s)
    return '\n'.join(out + [p + ';' for p in protos] + body), tables


def camel(name):
    return ''.join(w[:1].upper() + w[1:] for w in name.split('_') if w)


def drop(src, start):
    """src without the top-level item that starts at start"""
    end = re.compile(r'(?m)^[}\]];?\n').search(src, start).end()
    return src[:start], src[end:]


def finish(bi, words, musl):
    bi = bi[bi.index('import std.crt;\n') + len('import std.crt;\n'):]
    # the tables: constant data in place of c2bi's filled statics
    for name, ws in words.items():
        for pat in [r'(?m)^const \[\d+\]u32 g_%s_data = \[', r'(?m)^@noinline\nfn g_%s_fill\(']:
            m = re.search(pat % name, bi)
            if m:
                a, b = drop(bi, m.start())
                bi = a + b.lstrip('\n')
        m = re.search(r'(?m)^fn g_%s\(\) : (\*.*?) unsafe \{' % name, bi)
        a, b = drop(bi, m.start())
        const = 'EFI_' + name.strip('_').upper()
        rows = ''.join('    %s,\n' % ', '.join('0x%016xu64' % w for w in ws[i:i + 4]) for i in range(0, len(ws), 4))
        bi = a + 'const [%d]u64 %s = [\n%s];\n\nfn efi%s() : %s unsafe { mem.cast<%s>(mem.addr(%s[0])) }\n' % (
            len(ws), const, rows, 'Tab' + camel(name), m.group(1), m.group(1)[1:], const) + b
        bi = re.sub(r'\bg_%s\(\)' % name, 'efiTab%s()' % camel(name), bi)
    # the functions PRELUDE defines, which c2bi has as stubs
    for m in reversed(list(re.finditer(r'(?m)^(//.*\n)*fn m_\w+\(', bi))):
        a, b = drop(bi, m.start())
        bi = a + b.lstrip('\n')
    bi = re.sub(r'\bm_(\w+)\(', lambda m: 'efi%s(' % camel(m.group(1)), bi)
    bi = bi.replace('crt.ftoi_i32(', 'i32(')
    # std's names (c2bi ends a name that is also Bismuth's with _)
    for n in re.findall(r'(?m)^struct (\w+)', bi):
        bi = re.sub(r'\b%s\b' % n, 'Efi' + camel(n), bi)
    public = {f for f in FILES if not f.startswith('__')} - INTERNAL
    for n in re.findall(r'(?m)^fn (\w+)\(', bi):
        if n.startswith('efi'):
            continue
        # (efiRound is another function of std.core's)
        new = 'efi' + ('K' + camel(n[3:]) if n.startswith('c__') else camel(re.sub('^round', 'math_round', n)))
        bi = re.sub(r'(?<![\w.])%s(?=\()' % n, new, bi)
        if n.rstrip('_') in public:
            bi = bi.replace('fn %s(' % new, '@cname("%s") export c fn %s(' % (n.rstrip('_'), new), 1)
            public.remove(n.rstrip('_'))
    assert not public, public
    # C's conversions of constants
    bi = re.sub(r'\b([ui](?:32|64))\.wrap\((\d+)i32\)', lambda m: '%s(%s)' % m.groups(), bi)
    bi = re.sub(r'\bf64\((\d+)i32\)', r'\1.0f64', bi)
    notice = open(musl + '/COPYRIGHT').read().split('-' * 70)[1].strip()
    head = '''// The C math functions of the osmx and uefi targets, which have no C library:
// musl 1.2.5's, bit for bit. bic links only the ones a program calls (see
// lower.bi's genRuntime). Written by tools/libm/genlibm.py; DO NOT EDIT.
//
%s
//
// Portions are Copyright (C) 1993, 2004 by Sun Microsystems, Inc. (permission
// to use, copy, modify, and distribute this software is freely granted,
// provided that this notice is preserved), Copyright (c) 2017-2018, Arm
// Limited (MIT), Copyright (c) 2008 Steven G. Kargl, David Schultz, Bruce D.
// Evans, and Copyright (c) 2005-2011 David Schultz.

''' % '\n'.join(('// ' + l).rstrip() for l in notice.split('\n'))
    return head + PRELUDE + bi


def main():
    musl, bic = sys.argv[1], os.path.abspath(sys.argv[2])
    work = sys.argv[3] if len(sys.argv) > 3 else 'libm-work'
    os.makedirs(work, exist_ok=True)
    src, tables = join(musl)
    open(work + '/libm.c', 'w').write(src)
    open(work + '/shim.c', 'w').write(SHIM)
    dump = SHIM + '#include <stdio.h>\n#include "libm.c"\nint main(void) {\n'
    for t in tables:
        dump += '{ uint64_t w[(sizeof %s + 7) / 8] = {0}; memcpy(w, &%s, sizeof %s); printf("%s");' % (t, t, t, t)
        dump += ' for (unsigned i = 0; i < sizeof w / 8; i++) printf(" %llx", (unsigned long long)w[i]); printf("\\n"); }\n'
    open(work + '/tables.c', 'w').write(dump + 'return 0; }\n')
    subprocess.run(['cc', '-w', '-fno-builtin', '-o', work + '/tables', work + '/tables.c', '-lm'], check=True)
    words = {}
    for l in subprocess.run([work + '/tables'], check=True, capture_output=True, text=True).stdout.splitlines():
        name, *ws = l.split()
        words[name] = [int(w, 16) for w in ws]
    subprocess.run([bic, 'c2bi', 'libm.c', '-o', 'libm.bi'], cwd=work, check=True)
    out = finish(open(work + '/libm.bi').read(), words, musl)
    root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    dest = root + '/std/core/math_uefi.bi'
    open(dest, 'w').write(out)
    subprocess.run([bic, 'fmt', '-w', dest], check=True)
    left = sorted(set(re.findall(r'\bcrt\.\w+', out)))
    print('wrote %s: %d tables%s' % (dest, len(words), '; STILL FROM std.crt: ' + ' '.join(left) if left else ''))


main()
