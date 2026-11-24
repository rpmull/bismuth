/* A header that exercises bic bindgen: one of each kind of declaration. */
#ifndef WIDGETS_H
#define WIDGETS_H
#include <stddef.h>
#include <stdint.h>
#include "widgets_types.h"

#define WIDGETS_VERSION "1.2 {beta}"
#define MAX_WIDGETS 64
#define BIG_MASK 0xFFFFFFFFull
#define TICK_SECONDS 0.25f
#define RATIO 1.5
#define FLAGS (1 << 3)
#define DEFAULT_SIZE ((Size){ .w = 640, .h = 480 })
#define MAKE_ID(a, b) ((a) << 8 | (b))
#define FLAG_RED 0x1
#define FLAG_BLUE 0x2
#define FLAG_PURPLE (FLAG_RED | FLAG_BLUE)
#define FLAG_ALL (0 | FLAG_PURPLE | (FLAG_BLUE << 2))
#define HIGH_BIT UINT64_C(0x8000000000000000)
#define LOW_WORD ((uint32_t)~0u)
#define FIRST_ID (MAKE_ID(1, 2))

typedef enum Shape { SHAPE_BOX, SHAPE_CIRCLE = 4, SHAPE_LINE } Shape;
typedef struct Widget Widget;           /* opaque */
typedef void (*Callback)(Widget *w, void *user);
typedef union Value { int i; double d; char bytes[3]; } Value;

typedef struct Info {
    uint32_t id;
    long ticks;                         /* 4 bytes on Windows */
    Shape shape;
    Size size;
    char name[16];
    Callback onClick;
    const char *label;
} Info;

Widget *widget_new(const char *name, Shape shape);
void widget_free(Widget *w);
long widget_ticks(const Widget *w);
size_t widget_count(void);
int widget_log(const char *fmt, ...);
void widget_set(Widget *w, Info info, Value v);
int widget_type(int type, unsigned long flags);
static inline int widget_twice(int x) { return 2 * x; }
// @bi.safe
int widget_id(Widget *w);
extern int widget_debug;
#endif
