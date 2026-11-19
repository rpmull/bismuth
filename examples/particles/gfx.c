#include "gfx.h"
#include <stdio.h>

/* Visual Studio's cl (and clang-cl) export only the functions they're told
 * to from a DLL; MinGW and Linux/macOS compilers export them all */
#ifdef _MSC_VER
#pragma comment(linker, "/EXPORT:InitWindow")
#pragma comment(linker, "/EXPORT:CloseWindow")
#pragma comment(linker, "/EXPORT:WindowShouldClose")
#pragma comment(linker, "/EXPORT:GetFrameTime")
#pragma comment(linker, "/EXPORT:LoadDefaultTexture")
#pragma comment(linker, "/EXPORT:DrawPixel")
#pragma comment(linker, "/EXPORT:FrameCount")
#endif

static int frames;
static int open;

void InitWindow(int w, int h, const char *title) { open = 1; printf("[gfx] window %dx%d \"%s\"\n", w, h, title); }
void CloseWindow(void) { open = 0; printf("[gfx] closed after %d frames\n", frames); }
bool WindowShouldClose(void) { return frames++ >= MAX_FRAMES; }
float GetFrameTime(void) { return 1.0f / 60.0f; }
Texture LoadDefaultTexture(void) { Texture t = { 1, 16, 16 }; return t; }
void DrawPixel(int x, int y, Color c) { (void)x; (void)y; (void)c; }
int FrameCount(void) { return frames; }
