/* gfx: a tiny headless stand-in for a graphics library (raylib-style API),
 * used by examples/particles. Build: cc -shared -fPIC -o libgfx.so gfx.c
 * (gfx.dll on Windows: cc -shared -o gfx.dll gfx.c, or cl /LD gfx.c;
 * libgfx.dylib on macOS); gfx.bi holds its bindings. */
#ifndef GFX_H
#define GFX_H
#include <stdbool.h>

typedef struct Color { unsigned char r, g, b, a; } Color;
typedef struct Texture { unsigned int id; int width; int height; } Texture;

#define RED   (Color){ 230, 41, 55, 255 }
#define BLUE  (Color){ 0, 121, 241, 255 }
#define GRAY  (Color){ 130, 130, 130, 255 }
#define MAX_FRAMES 3

void InitWindow(int width, int height, const char *title);
void CloseWindow(void);
bool WindowShouldClose(void);
float GetFrameTime(void);
Texture LoadDefaultTexture(void);
void DrawPixel(int x, int y, Color c);
int FrameCount(void);
#endif
