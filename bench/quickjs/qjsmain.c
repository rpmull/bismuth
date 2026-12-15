/* A minimal QuickJS runner for benchmarks: qjsmain file.js
   Globals: print(...) to stdout, eprint(...) to stderr. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "quickjs.h"

static JSValue js_print_to(JSContext *ctx, FILE *f, int argc, JSValueConst *argv)
{
    int i;
    const char *str;
    size_t len;
    for (i = 0; i < argc; i++) {
        if (i != 0)
            fputc(' ', f);
        str = JS_ToCStringLen(ctx, &len, argv[i]);
        if (!str)
            return JS_EXCEPTION;
        fwrite(str, 1, len, f);
        JS_FreeCString(ctx, str);
    }
    fputc('\n', f);
    return JS_UNDEFINED;
}

static JSValue js_print(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv)
{
    return js_print_to(ctx, stdout, argc, argv);
}

static JSValue js_eprint(JSContext *ctx, JSValueConst this_val, int argc, JSValueConst *argv)
{
    return js_print_to(ctx, stderr, argc, argv);
}

int main(int argc, char **argv)
{
    JSRuntime *rt;
    JSContext *ctx;
    JSValue global, val;
    FILE *f;
    char *buf;
    long n;
    int ret = 0;

    if (argc < 2) {
        fprintf(stderr, "usage: qjsmain file.js\n");
        return 2;
    }
    f = fopen(argv[1], "rb");
    if (!f) {
        fprintf(stderr, "qjsmain: cannot open %s\n", argv[1]);
        return 2;
    }
    fseek(f, 0, SEEK_END);
    n = ftell(f);
    fseek(f, 0, SEEK_SET);
    buf = malloc(n + 1);
    if (fread(buf, 1, n, f) != (size_t)n) {
        fprintf(stderr, "qjsmain: cannot read %s\n", argv[1]);
        return 2;
    }
    buf[n] = '\0';
    fclose(f);

    rt = JS_NewRuntime();
    ctx = JS_NewContext(rt);
    global = JS_GetGlobalObject(ctx);
    JS_SetPropertyStr(ctx, global, "print", JS_NewCFunction(ctx, js_print, "print", 1));
    JS_SetPropertyStr(ctx, global, "eprint", JS_NewCFunction(ctx, js_eprint, "eprint", 1));
    JS_FreeValue(ctx, global);

    val = JS_Eval(ctx, buf, n, argv[1], JS_EVAL_TYPE_GLOBAL);
    if (JS_IsException(val)) {
        JSValue exc = JS_GetException(ctx);
        const char *s = JS_ToCString(ctx, exc);
        fprintf(stderr, "qjsmain: %s\n", s ? s : "exception");
        JS_FreeCString(ctx, s);
        JS_FreeValue(ctx, exc);
        ret = 1;
    }
    JS_FreeValue(ctx, val);
    fflush(stdout);
    free(buf);
    JS_FreeContext(ctx);
    JS_FreeRuntime(rt);
    return ret;
}
