#include <stddef.h>
void *memcpy(void *, const void *, size_t); void *memset(void *, int, size_t); int memcmp(const void *, const void *, size_t); size_t strlen(const char *);
struct big { int a[40]; };
static struct big g1, g2;
int m_test(int n) {
    memset(&g1, 0, sizeof g1);
    for (int i = 0; i < 40; i++) g1.a[i] = i * n;
    g2 = g1;
    int s = 0; for (int i = 0; i < 40; i++) s += g2.a[i];
    return s + (memcmp(&g1, &g2, sizeof g1) == 0 ? 1000 : 0) + (int)strlen("abcdef");
}
