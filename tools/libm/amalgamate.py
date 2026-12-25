# Joins the files of musl's libm that std needs on OSMX and UEFI into one C
# file: python3 amalgamate.py MUSL OUT.c, with MUSL musl's source folder.
import re, sys
M=sys.argv[1]+'/src/math/'
data='exp_data log_data pow_data log2_data exp2f_data logf_data log2f_data powf_data'.split()
fns='''__math_xflow __math_uflow __math_oflow __math_divzero __math_invalid
__math_xflowf __math_uflowf __math_oflowf __math_divzerof __math_invalidf
trunc floor ceil round truncf floorf ceilf roundf scalbn fmod fmodf
exp exp2 expm1 log log2 log10 log1p pow
__rem_pio2_large __rem_pio2 __sin __cos __tan sin cos tan
asin acos atan atan2 __expo2 sinh cosh tanh asinh acosh atanh cbrt hypot
expf exp2f logf log2f powf __rem_pio2f __sindf __cosdf __tandf sinf cosf tanf hypotf'''.split()
undef=set()
out=['''#include <stdint.h>
typedef double double_t; typedef float float_t;
#define hidden
#define WANT_ROUNDING 1
#define TOINT_INTRINSICS 0
#define issignalingf_inline(x) 0
#define issignaling_inline(x) 0
#define predict_true(x) (x)
#define predict_false(x) (x)
#define INFINITY __builtin_inff()
#define NAN __builtin_nanf("")
#define FLT_EVAL_METHOD 0
#define M_PI_2 1.57079632679489661923
#define isnan(x) ((x) != (x))
#define DBL_EPSILON 2.22044604925031308085e-16
#define FLT_EPSILON 1.1920928955078125e-07F
#define eval_as_float(x) (x)
#define eval_as_double(x) (x)
#define fp_barrier(x) (x)
#define fp_barrierf(x) (x)
#define fp_force_eval(x) ((void)0)
#define fp_force_evalf(x) ((void)0)
#define FORCE_EVAL(x) ((void)0)
double fabs(double); float fabsf(float); double sqrt(double); float sqrtf(float);
''']
h=open(sys.argv[1]+'/src/internal/libm.h').read()
a=h.index('#define asuint(f)')
h=h[a:h.rindex('#endif')]
h=re.sub(r'(?m)^hidden long double.*\n|^hidden int __rem_pio2l.*\n|^extern int.*\n|^hidden .*lgamma.*\n','',h)
h=re.sub(r'#if LDBL_MANT_DIG != DBL_MANT_DIG\n#endif\n','',h)
out.append(h)
protos=[]
for d in data:
    s=open(M+d+'.h').read()
    out.append(re.sub(r'(?m)^#include.*\n','',s))
def clean(s): return re.sub(r'(?m)^#include.*\n|^weak_alias.*\n','',s)
body=[]
for f in fns+data:
    s=clean(open(M+f+'.c').read())
    names=re.findall(r'(?m)^#\s*define\s+(\w+)',s)
    # statics get the file's name
    st=set(re.findall(r'(?m)^static (?:inline )?(?:const )?(?:\w+ )*?\*?(\w+)\s*(?:\(|\[|=|,)',s))
    st|=set(re.findall(r'(?m)^(\w+)\s*=\s*[-0-9].*[,;]',s)) if re.search(r'(?m)^static const (double|float)\s*$',s) else set()
    for m in re.finditer(r'(?ms)^static const (?:double|float|float_t|double_t|int32_t|int|uint32_t)\b(.*?);',s):
        for n in re.findall(r'(?m)(?:^|,|\s)\*?(\w+)\s*(?:\[[^\]]*\])?\s*=',m.group(1)): st.add(n)
    st-=set('double float int'.split())
    body.append('/* === %s.c */'%f)
    for n in sorted(st): body.append('#define %s %s_%s'%(n,f.strip('_'),n))
    body.append(s)
    for n in sorted(st|set(names)): body.append('#undef %s'%n)
protos=re.findall(r'(?m)^((?:double|float|int|hidden double) \w+\([^;{]*\))\s*\{','\n'.join(body))
out+= [p+';' for p in protos]
open(sys.argv[2],'w').write('\n'.join(out+body))
